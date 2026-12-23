import Accelerate
import CoreML
import Foundation

/// O timbre de uma fala: 192 números que mudam pouco entre as falas de uma pessoa e muito de uma pessoa para outra. Modelo
/// CAM++ (3D-Speaker, Apache 2.0), dentro do app (Modelos/ImpressaoDaVoz.mlpackage, 14 MB). Cada fala entra sozinha: tirar
/// o timbre de um recorte no meio da conversa pega também a voz do vizinho.
final class ImpressaoVoz {
    static let numeros = 192
    private static let vagas = 16, quadros = 150         // o modelo recebe 16 janelas de 1,5 s por vez

    private let modelo: MLModel
    private let faixas = FaixasDeMel()

    init(onde: MLComputeUnits = .cpuAndNeuralEngine, modelo url: URL? = Bundle.main.url(forResource: "ImpressaoDaVoz", withExtension: "mlmodelc")) throws {
        guard let url else { throw ErroApp("O modelo do timbre não veio nesta versão do app.") }
        let c = MLModelConfiguration()
        c.computeUnits = onde
        modelo = try MLModel(contentsOf: url, configuration: c)
    }

    /// O timbre de cada fala (comprimento 1), na ordem; nil nas que são curtas demais.
    static func tirar(_ amostras: [Float], _ falas: [(inicio: Double, fim: Double)],
                      avisar: ((Double) -> Void)? = nil) throws -> [[Float]?] {
        do {
            return try ImpressaoVoz().timbres(amostras, falas, avisar: avisar)
        } catch let e where !(e is CancellationError) {
            // o Neural Engine recusou: o processador faz a mesma conta, mais devagar
            return try ImpressaoVoz(onde: .cpuOnly).timbres(amostras, falas, avisar: avisar)
        }
    }

    func timbres(_ amostras: [Float], _ falas: [(inicio: Double, fim: Double)], avisar: ((Double) -> Void)? = nil) throws -> [[Float]?] {
        var soma = [[Float]](repeating: [], count: falas.count)
        var fila: [(fala: Int, janela: [Float])] = []
        func rodar() throws {
            guard !fila.isEmpty else { return }
            try Task.checkCancellation()
            for (z, v) in try passar(fila.map(\.janela)).enumerated() {
                let f = fila[z].fala, u = Vozes.normalizar(v)
                if soma[f].isEmpty { soma[f] = u } else { for d in u.indices { soma[f][d] += u[d] } }
            }
            avisar?(Double(fila[fila.count - 1].fala + 1) / Double(falas.count))
            fila.removeAll(keepingCapacity: true)
        }
        for (k, f) in falas.enumerated() where f.fim - f.inicio >= Conferencia.menorFala {
            for j in janelas(amostras, f) {
                fila.append((k, j))
                if fila.count == Self.vagas { try rodar() }
            }
        }
        try rodar()
        return soma.map { $0.isEmpty ? nil : Vozes.normalizar($0) }
    }

    /// A fala em janelas de 1,5 s (a curta se repete até encher uma; a comprida vira várias, espalhadas por ela).
    private func janelas(_ amostras: [Float], _ f: (inicio: Double, fim: Double)) -> [[Float]] {
        let a = max(0, Int(f.inicio * 16000)), b = min(amostras.count, Int(f.fim * 16000))
        let q = Self.quadros, m = FaixasDeMel.faixas
        guard b - a >= FaixasDeMel.quadro else { return [] }
        let t = (b - a - FaixasDeMel.quadro) / FaixasDeMel.passo + 1
        // fala de um minuto ou mais: 24 janelas bastam
        let partes = t <= q ? 1 : min(24, (t - q + 99) / 100 + 1)
        let salto: Double = partes == 1 ? 0 : Double(t - q) / Double(partes - 1)
        return (0..<partes).map { (p: Int) -> [Float] in
            let de = Int((salto * Double(p)).rounded())
            let n = min(q, t)
            var e = faixas.calcular(amostras, de: a + de * FaixasDeMel.passo, quadros: n)
            if n < q { for i in (n * m)..<(q * m) { e.append(e[i % (n * m)]) } }
            // tira a média de cada faixa: some o som do microfone e da linha, fica o da voz
            for c in 0..<m {
                var s: Float = 0
                for z in 0..<q { s += e[z * m + c] }
                s /= Float(q)
                for z in 0..<q { e[z * m + c] -= s }
            }
            return e
        }
    }

    private func passar(_ js: [[Float]]) throws -> [[Float]] {
        try autoreleasepool {
            let tamanho = Self.quadros * FaixasDeMel.faixas
            let x = try MLMultiArray(shape: [NSNumber(value: Self.vagas), NSNumber(value: Self.quadros), NSNumber(value: FaixasDeMel.faixas)],
                                     dataType: .float32)
            x.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in
                for n in 0..<(Self.vagas * tamanho) { p[n] = n / tamanho < js.count ? js[n / tamanho][n % tamanho] : 0 }
            }
            let r = try modelo.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input_features": MLFeatureValue(multiArray: x)]))
            guard let e = r.featureValue(for: "embeddings")?.multiArrayValue, e.shape.count == 2, e.shape[1].intValue == Self.numeros else {
                throw ErroApp("O modelo do timbre devolveu um formato inesperado.")
            }
            let vs = js.indices.map { n in (0..<Self.numeros).map { e[[NSNumber(value: n), NSNumber(value: $0)]].floatValue } }
            guard vs.allSatisfy({ v in v.allSatisfy(\.isFinite) && v.contains { $0 != 0 } }) else {
                throw ErroApp("O modelo do timbre devolveu números inválidos.")
            }
            return vs
        }
    }
}

/// O espectro que o CAM++ espera: 80 faixas (escala mel) a cada 10 ms, na mesma conta do Kaldi.
final class FaixasDeMel {
    static let faixas = 80, quadro = 400, passo = 160
    private static let fft = 512
    private let dft: vDSP_DFT_Setup
    private let janela: [Float]
    private var pesos: [(de: Int, valores: [Float])] = []

    init() {
        dft = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.fft), .FORWARD)!
        let volta: Double = 2 * Double.pi / Double(Self.quadro - 1)
        janela = (0..<Self.quadro).map { (i: Int) -> Float in
            let c: Double = cos(volta * Double(i))
            return Float(pow(0.5 - 0.5 * c, 0.85))
        }
        func mel(_ f: Double) -> Double { 1127 * log(1 + f / 700) }
        let baixo = mel(20), largura = (mel(8000) - baixo) / Double(Self.faixas + 1)
        for b in 0..<Self.faixas {
            let e = baixo + Double(b) * largura, c = e + largura, d = c + largura
            var de = -1
            var v: [Float] = []
            for i in 0..<(Self.fft / 2) {
                let m = mel(16000 / Double(Self.fft) * Double(i))
                guard m > e, m < d else { continue }
                if de < 0 { de = i }
                v.append(Float(m <= c ? (m - e) / (c - e) : (d - m) / (d - c)))
            }
            pesos.append((max(0, de), v))
        }
    }

    deinit { vDSP_DFT_DestroySetup(dft) }

    /// `quadros` × 80 números, a partir da amostra `de`.
    func calcular(_ x: [Float], de: Int, quadros: Int) -> [Float] {
        var saida: [Float] = []
        saida.reserveCapacity(quadros * Self.faixas)
        var re = [Float](repeating: 0, count: Self.fft), rs = re, js = re
        let im = re
        for q in 0..<quadros {
            let a = de + q * Self.passo
            var media: Float = 0
            for i in 0..<Self.quadro { re[i] = x[a + i]; media += re[i] }
            media /= Float(Self.quadro)
            for i in 0..<Self.quadro { re[i] -= media }
            for i in stride(from: Self.quadro - 1, to: 0, by: -1) { re[i] -= 0.97 * re[i - 1] }
            re[0] -= 0.97 * re[0]
            for i in 0..<Self.quadro { re[i] *= janela[i] }
            for i in Self.quadro..<Self.fft { re[i] = 0 }
            vDSP_DFT_Execute(dft, re, im, &rs, &js)
            for p in pesos {
                var e: Float = 0
                for (z, w) in p.valores.enumerated() { let i = p.de + z; e += w * (rs[i] * rs[i] + js[i] * js[i]) }
                saida.append(log(max(e, Float.ulpOfOne)))
            }
        }
        return saida
    }
}
