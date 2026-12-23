import Accelerate
import CoreML
import Foundation

// Nemotron 3 Diarization, da NVIDIA (99 milhões de parâmetros, licença OpenMDW 1.1): ouve a conversa inteira e diz, a cada
// 10 ms, quem está falando, até 8 pessoas e inclusive duas ao mesmo tempo. A versão para o iPhone (Core ML) é da
// FluidInference. As contas em volta do modelo (o espectro, a memória de vozes e o que entra nela) foram adaptadas do
// FluidAudio, © 2025 Fluid Inference, licença Apache 2.0 (Modelos/LICENCA-Apache-2.0.txt):
// https://github.com/FluidInference/FluidAudio, pasta Sources/FluidAudio/Diarizer/Nemotron3. Mudanças: só o formato que o
// app usa ("c128-split-w8a8"), o espectro calculado aos poucos, sem guardar o da gravação inteira, e nomes em português.

/// Roda o modelo sobre uma gravação. Ele ouve 10,24 s por vez, junto com uma memória das vozes que já apareceram: é o que
/// mantém a mesma pessoa com o mesmo número do começo ao fim.
final class Nemotron {
    static let pessoas = 8
    static let passo = 0.01

    private let modelo: MLModel
    private let projecao: [Float]                        // 1024 × 512
    private let memoria: MemoriaDeVozes
    private let espectro = EspectroNemotron()

    /// pasta: onde estão as duas tabelas que acompanham o modelo.
    init(modelo url: URL, tabelas pasta: URL, onde: MLComputeUnits = .cpuAndNeuralEngine) throws {
        projecao = try Self.tabela("pre_encode_proj_t.bin", 1024 * MemoriaDeVozes.d, em: pasta)
        memoria = MemoriaDeVozes(silencio: try Self.tabela("learnable_sil_emb.bin", MemoriaDeVozes.d, em: pasta))
        let c = MLModelConfiguration()
        c.computeUnits = onde
        modelo = try MLModel(contentsOf: url, configuration: c)
    }

    /// Uma tabela de números guardada em arquivo (float32).
    private static func tabela(_ nome: String, _ n: Int, em pasta: URL) throws -> [Float] {
        let d = try Data(contentsOf: pasta.appendingPathComponent(nome))
        guard d.count == n * 4 else { throw ErroApp("O arquivo \(nome) do modelo das vozes está incompleto.") }
        return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Quanto cada pessoa fala em cada quadro de 10 ms: [quadros × 8], de 0 a 1.
    func ouvir(_ amostras: [Float], progresso: ((Double) -> Void)? = nil) throws -> [Float] {
        memoria.zerar()
        let total = espectro.quadros(amostras.count)
        var saida: [Float] = []
        saida.reserveCapacity(total * Self.pessoas)
        var de = 0
        while de < total {
            try Task.checkCancellation()
            try autoreleasepool {
                let ate = min(de + MemoriaDeVozes.nucleo * 8, total)
                let direita = min(MemoriaDeVozes.contexto * 8, total - ate)
                let mel = espectro.calcular(amostras, de: de, quadros: ate + direita - de)
                saida += try passar(mel, quadros: ate + direita - de, direita: (direita + 7) / 8)
                de = ate
            }
            progresso?(Double(de) / Double(total))
        }
        let n = min(total, saida.count / Self.pessoas) * Self.pessoas
        saida.removeSubrange(n...)
        guard saida.allSatisfy(\.isFinite) else { throw ErroApp("O modelo das vozes devolveu números inválidos.") }
        return saida
    }

    /// Um bloco: junta memória, fila e o som novo, roda o modelo e atualiza a memória. Devolve as notas do som novo.
    private func passar(_ mel: [Float], quadros: Int, direita: Int) throws -> [Float] {
        let d = MemoriaDeVozes.d, t = MemoriaDeVozes.tamanho
        let cabem = MemoriaDeVozes.nucleo + MemoriaDeVozes.contexto
        // cada 8 quadros do espectro viram um vetor (8 × 128 = 1024 números), projetado para 512
        var x = mel
        x += [Float](repeating: 0, count: cabem * 1024 - mel.count)
        var novos = [Float](repeating: 0, count: cabem * d)
        vDSP_mmul(x, 1, projecao, 1, &novos, 1, vDSP_Length(cabem), vDSP_Length(d), 1024)
        let n = (quadros + 7) / 8

        let junto = try MLMultiArray(shape: [1, NSNumber(value: t), NSNumber(value: d)], dataType: .float32)
        let vale = memoria.quantos + memoria.naFila + n
        junto.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in
            var k = 0
            for v in [memoria.guardados[0..<(memoria.quantos * d)], memoria.fila[0..<(memoria.naFila * d)], novos[0..<(n * d)]] {
                for z in v { p[k] = z; k += 1 }
            }
            while k < t * d { p[k] = 0; k += 1 }
        }
        let atencao = try MLMultiArray(shape: [1, 1, 1, NSNumber(value: t)], dataType: .float32)
        atencao.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in for k in 0..<t { p[k] = k < vale ? 0 : -30000 } }
        let mascara = try MLMultiArray(shape: [1, NSNumber(value: t), 1], dataType: .float32)
        mascara.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in for k in 0..<t { p[k] = k < vale ? 1 : 0 } }

        let r = try modelo.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "packed": MLFeatureValue(multiArray: junto), "attn_bias": MLFeatureValue(multiArray: atencao),
            "output_mask": MLFeatureValue(multiArray: mascara)]))
        guard let grossas = r.featureValue(for: "speaker_preds")?.multiArrayValue,
              let finas = r.featureValue(for: "speaker_preds_10ms")?.multiArrayValue else {
            throw ErroApp("O modelo das vozes devolveu um formato inesperado.")
        }
        return memoria.atualizar(novos: novos, quantos: n, direita: direita, notas: try Self.numeros(grossas, t),
                                 finas: try Self.numeros(finas, t * 8))
    }

    /// Uma saída [1, linhas, 8] em números comuns. As linhas podem vir com folga entre elas.
    private static func numeros(_ m: MLMultiArray, _ linhas: Int) throws -> [Float] {
        let c = pessoas
        guard m.shape.map(\.intValue) == [1, linhas, c] else { throw ErroApp("O modelo das vozes devolveu um formato inesperado.") }
        let p1 = m.strides[1].intValue, p2 = m.strides[2].intValue
        var v = [Float](repeating: 0, count: linhas * c)
        switch m.dataType {
        case .float16:
            m.withUnsafeBufferPointer(ofType: Float16.self) { p in for l in 0..<linhas { for k in 0..<c { v[l * c + k] = Float(p[l * p1 + k * p2]) } } }
        case .float32:
            m.withUnsafeBufferPointer(ofType: Float.self) { p in for l in 0..<linhas { for k in 0..<c { v[l * c + k] = p[l * p1 + k * p2] } } }
        default:
            for l in 0..<linhas { for k in 0..<c { v[l * c + k] = m[[0, NSNumber(value: l), NSNumber(value: k)]].floatValue } }
        }
        return v
    }
}

/// O que o modelo lembra da conversa: até 264 momentos (de 80 ms) que melhor mostram cada voz, mais uma fila com os 40 últimos.
/// Porte do `streaming_update_async` do NeMo, via FluidAudio (Nemotron3StateUpdater.swift).
final class MemoriaDeVozes {
    static let d = 512                                   // números por momento
    static let nucleo = 128, contexto = 4                // momentos novos por bloco e os que só servem de contexto à direita
    static let vagas = 264, vagasFila = 40, renova = 40
    static let tamanho = vagas + vagasFila + nucleo + contexto
    private static let s = Nemotron.pessoas

    private let silencio: [Float]
    private(set) var guardados = [Float](repeating: 0, count: vagas * d)
    private(set) var quantos = 0
    private(set) var fila = [Float](repeating: 0, count: vagasFila * d)
    private(set) var naFila = 0
    private var notasGuardadas = [Float](repeating: 0, count: vagas * s)
    private var jaResumiu = false

    init(silencio: [Float]) { self.silencio = silencio }

    func zerar() { quantos = 0; naFila = 0; jaResumiu = false }

    /// novos: os vetores do bloco (`quantos` válidos, contando os `direita` de contexto). notas e finas: a saída do modelo, na
    /// ordem memória, fila, bloco. Devolve as notas finas do que é novo.
    func atualizar(novos: [Float], quantos n: Int, direita: Int, notas: [Float], finas: [Float]) -> [Float] {
        let d = Self.d, s = Self.s
        let bloco = max(0, n - direita)                  // o contexto à direita volta no bloco seguinte
        let daMemoria = notas[0..<(quantos * s)]
        let aqui = quantos + naFila
        let resultado = Array(finas[(aqui * 8 * s)..<((aqui + bloco) * 8 * s)])

        // fila + bloco: os mais antigos saem da fila e disputam lugar na memória
        let soma = naFila + bloco
        var saem = soma > Self.vagasFila ? min(soma, max(Self.renova, soma - Self.vagasFila)) : 0
        if bloco == 0 { saem = naFila }
        let vetores = Array(fila[0..<(naFila * d)] + novos[0..<(bloco * d)])
        let notasTodas = Array(notas[(quantos * s)..<((aqui + bloco) * s)])
        for k in 0..<((soma - saem) * d) { fila[k] = vetores[saem * d + k] }

        let depois = quantos + saem
        if depois > Self.vagas {
            // na primeira vez valem as notas de agora; depois, as que cada momento tinha quando entrou
            let v = Array(guardados[0..<(quantos * d)]) + vetores[0..<(saem * d)]
            let p = (jaResumiu ? Array(notasGuardadas[0..<(quantos * s)]) : Array(daMemoria)) + notasTodas[0..<(saem * s)]
            resumir(v, p, depois)
            quantos = Self.vagas
            jaResumiu = true
        } else if saem > 0 {
            for k in 0..<(saem * d) { guardados[quantos * d + k] = vetores[k] }
            for k in 0..<(saem * s) { notasGuardadas[quantos * s + k] = notasTodas[k] }
            quantos = depois
        }
        naFila = soma - saem
        return resultado
    }

    // MARK: escolher o que fica (`_compress_spkcache` do NeMo)

    private func resumir(_ v: [Float], _ p: [Float], _ n: Int) {
        let d = Self.d, s = Self.s, cabem = Self.vagas
        let porPessoa = cabem / s - 1                    // um lugar por pessoa fica para o silêncio
        var nota = Self.valor(p, n)
        Self.tirarFracos(p, &nota, n, minimo: Int(Float(porPessoa) * 0.5))
        for q in cabem..<max(cabem, n) { for k in 0..<s where nota[q * s + k] != -.infinity { nota[q * s + k] += 0.05 } }   // os recentes
        Self.reforcar(&nota, n, melhores: Int(Float(porPessoa) * 0.75), 2 * logf(2))
        Self.reforcar(&nota, n, melhores: Int(Float(porPessoa) * 1.5), logf(2))
        nota += [Float](repeating: .infinity, count: s)

        // os melhores entre todos os pares (pessoa, momento), depois em ordem de pessoa e de tempo
        let todos = n + 1
        var ordem: [(nota: Float, par: Int)] = []
        for i in 0..<(todos * s) {
            let x = nota[(i % todos) * s + i / todos]
            if x != -.infinity { ordem.append((x, i)) }
        }
        ordem.sort { a, b in a.nota == b.nota ? a.par < b.par : a.nota > b.nota }
        let ficam = ordem.prefix(cabem).map(\.par).sorted()
        var novos = [Float](repeating: 0, count: cabem * d), notas = [Float](repeating: 0, count: cabem * s)
        for z in 0..<cabem {
            let q = z < ficam.count ? ficam[z] % todos : n
            if q >= n {
                for k in 0..<d { novos[z * d + k] = silencio[k] }
            } else {
                for k in 0..<d { novos[z * d + k] = v[q * d + k] }
                for k in 0..<s { notas[z * s + k] = p[q * s + k] }
            }
        }
        guardados = novos
        notasGuardadas = notas
    }

    /// O quanto um momento mostra bem uma voz: ela falando e as outras caladas.
    static func valor(_ p: [Float], _ n: Int) -> [Float] {
        let piso: Float = 0.25
        var r = [Float](repeating: 0, count: n * s)
        for q in 0..<n {
            var caladas: Float = 0
            for k in 0..<s { caladas += log(max(1 - p[q * s + k], piso)) }
            for k in 0..<s {
                let x = p[q * s + k]
                r[q * s + k] = log(max(x, piso)) - log(max(1 - x, piso)) + caladas + logf(2)
            }
        }
        return r
    }

    /// Fora o que não é fala e, para quem já tem momentos bons de sobra, os ruins.
    static func tirarFracos(_ p: [Float], _ nota: inout [Float], _ n: Int, minimo: Int) {
        for k in 0..<s {
            var bons = 0
            for q in 0..<n where p[q * s + k] > 0.5 && nota[q * s + k] > 0 { bons += 1 }
            for q in 0..<n where p[q * s + k] <= 0.5 || (nota[q * s + k] <= 0 && bons >= minimo) { nota[q * s + k] = -.infinity }
        }
    }

    /// Os melhores momentos de cada pessoa ganham um bônus: ninguém fica sem lugar na memória.
    static func reforcar(_ nota: inout [Float], _ n: Int, melhores: Int, _ bonus: Float) {
        guard melhores > 0 else { return }
        for k in 0..<s {
            var dela: [(nota: Float, quadro: Int)] = []
            for q in 0..<n where nota[q * s + k] != -.infinity { dela.append((nota[q * s + k], q)) }
            dela.sort { a, b in a.nota == b.nota ? a.quadro < b.quadro : a.nota > b.nota }
            for m in dela.prefix(melhores) { nota[m.quadro * s + k] += bonus }
        }
    }
}

/// O espectro que o modelo espera (o do NeMo): 128 faixas a cada 10 ms.
final class EspectroNemotron {
    static let faixas = 128
    private static let fft = 512, meio = 257, janelaTam = 400, passo = 160
    private let dft: vDSP_DFT_Setup
    private let janela: [Float]
    private let filtros: [Float]                         // faixas × 257

    init() {
        dft = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.fft), .FORWARD)!
        janela = (0..<Self.janelaTam).map { 0.5 * (1 - cos(2 * Float.pi * Float($0) / Float(Self.janelaTam - 1))) }
        // escala mel de Slaney (reta até 1 kHz, logarítmica depois), cada faixa com área 1
        let reta: Float = 200.0 / 3, curva: Float = log(6.4) / 27
        func mel(_ f: Float) -> Float { f >= 1000 ? 1000 / reta + log(f / 1000) / curva : f / reta }
        func hertz(_ m: Float) -> Float { m >= 1000 / reta ? 1000 * exp(curva * (m - 1000 / reta)) : m * reta }
        let topo = mel(8000)
        let pontos = (0..<(Self.faixas + 2)).map { hertz(topo * Float($0) / Float(Self.faixas + 1)) }
        var f = [Float](repeating: 0, count: Self.faixas * Self.meio)
        for b in 0..<Self.faixas {
            let (e, c, d) = (pontos[b], pontos[b + 1], pontos[b + 2])
            for i in 0..<Self.meio {
                let h = Float(i) * 16000 / Float(Self.fft)
                if h >= e && h < c { f[b * Self.meio + i] = 2 / (d - e) * (h - e) / (c - e) }
                else if h >= c && h <= d { f[b * Self.meio + i] = 2 / (d - e) * (d - h) / (d - c) }
            }
        }
        filtros = f
    }

    deinit { vDSP_DFT_DestroySetup(dft) }

    /// Quantos quadros sai de uma gravação com `n` amostras.
    func quadros(_ n: Int) -> Int { n > 0 ? 1 + (n + Self.fft - Self.janelaTam) / Self.passo : 0 }

    /// `quadros` × 128 números, a partir do quadro `de`. O quadro q olha 400 amostras em volta da amostra 160·q.
    func calcular(_ x: [Float], de: Int, quadros: Int) -> [Float] {
        var saida = [Float](repeating: 0, count: quadros * Self.faixas)
        var re = [Float](repeating: 0, count: Self.fft), rs = re, js = re
        let im = re, folga = (Self.fft - Self.janelaTam) / 2
        var forca = [Float](repeating: 0, count: Self.meio), linha = [Float](repeating: 0, count: Self.faixas)
        for q in 0..<quadros {
            let a = (de + q) * Self.passo - Self.janelaTam / 2
            for i in 0..<Self.janelaTam {
                let z = a + i
                // realce dos agudos: cada amostra menos 0,97 da anterior; fora da gravação é silêncio
                let v = z < 0 || z >= x.count ? 0 : z == 0 ? x[0] : x[z] - 0.97 * x[z - 1]
                re[folga + i] = v * janela[i]
            }
            vDSP_DFT_Execute(dft, re, im, &rs, &js)
            for i in 0..<Self.meio { forca[i] = rs[i] * rs[i] + js[i] * js[i] }
            vDSP_mmul(filtros, 1, forca, 1, &linha, 1, vDSP_Length(Self.faixas), 1, vDSP_Length(Self.meio))
            for b in 0..<Self.faixas { saida[q * Self.faixas + b] = log(linha[b] + 0x1p-24) }
        }
        return saida
    }
}
