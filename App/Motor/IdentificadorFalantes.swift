import Foundation
import CoreML
import WhisperKit
import SpeakerKit

/// Modelos que separam as vozes (pyannote, convertidos para o iPhone pela Argmax, que também faz o de
/// transcrição). São 11 MB, vêm do Hugging Face na 1ª vez e ficam em Application Support/ModelosFalantes.
enum ModelosFalantes {
    private static let repo = HubApiWrapper.Repo(id: "argmaxinc/speakerkit-coreml")
    private static let separador = ModelInfo.segmenter()
    private static let impressao = ModelInfo.embedder()
    private static let agrupador = ModelInfo.plda()

    static var raiz: URL {
        var u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ModelosFalantes", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        return u
    }

    /// Onde o pacote põe os arquivos do repositório, dentro de `raiz`.
    static let pasta: URL = HubApiWrapper(downloadBase: raiz).localRepoLocation(repo)

    static var impressaoDaVoz: URL { impressao.modelURL(baseURL: pasta).appendingPathComponent("SpeakerEmbedder.mlmodelc") }
    static var preparoDaVoz: URL { impressao.modelURL(baseURL: pasta).appendingPathComponent("SpeakerEmbedderPreprocessor.mlmodelc") }

    static var prontos: Bool {
        let modelos = [separador.modelURL(baseURL: pasta).appendingPathComponent("SpeakerSegmenter.mlmodelc"),
                       impressaoDaVoz, preparoDaVoz,
                       agrupador.modelURL(baseURL: pasta).appendingPathComponent("PldaProjector.mlmodelc")]
        return modelos.allSatisfy { m in
            ["coremldata.bin", "model.mil", "weights/weight.bin"].allSatisfy {
                FileManager.default.fileExists(atPath: m.appendingPathComponent($0).path)
            }
        }
    }

    static func tamanhoEmDisco() -> Int64 { ModeloCrisper.tamanho(raiz) }
    static func apagar() { try? FileManager.default.removeItem(at: raiz) }

    static func baixar(progresso: @escaping @Sendable (Double) -> Void) async throws {
        if prontos { return }
        do {
            _ = try await HubApiWrapper(downloadBase: raiz).snapshot(
                from: repo,
                matching: [separador.downloadPattern, impressao.downloadPattern, agrupador.downloadPattern],
                progressHandler: { p in progresso(p.fractionCompleted) })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ErroApp("Não consegui baixar os modelos que separam as vozes (11 MB). Confira a internet e tente de novo. (\(error.localizedDescription))")
        }
        try Task.checkCancellation()
        guard prontos else { throw ErroApp("Os modelos que separam as vozes vieram incompletos. Tente de novo.") }
    }
}

/// O pacote conta duas vezes de 0 a 100% (separar e depois agrupar): a barra só anda para a frente.
private final class SoParaFrente: @unchecked Sendable {
    private let trava = NSLock()
    private var maior = 0.0
    func passar(_ f: Double) -> Double {
        trava.lock(); defer { trava.unlock() }
        maior = max(maior, f)
        return maior
    }
}

/// Separa as vozes no próprio iPhone (processador e Neural Engine; nada vai para a internet).
actor IdentificadorFalantes {
    static let shared = IdentificadorFalantes()

    private func abrir() async throws -> SpeakerKit {
        try await SpeakerKit(PyannoteConfig(modelFolder: ModelosFalantes.pasta.path, download: false, load: false,
                                            verbose: false, logLevel: .error))
    }

    /// Carrega uma vez e solta: o iOS guarda a compilação para o Neural Engine.
    func aquecer() async throws {
        let kit = try await abrir()
        try await kit.ensureModelsLoaded()
        await kit.unloadModels()
        CacheCompilacao.marcar("falantes")
    }

    /// "De tanto a tanto, fala a pessoa N". pessoas: 0 = descobrir quantas são.
    func separar(_ amostras: [Float], pessoas: Int,
                 avisar: @escaping @Sendable (String, Double?) -> Void) async throws -> [TrechoFalante] {
        if !ModelosFalantes.prontos {
            avisar("Baixando os modelos das vozes (só na primeira vez)", 0)
            try await ModelosFalantes.baixar { p in avisar("Baixando os modelos das vozes (só na primeira vez)", p) }
        }
        avisar("Separando as vozes", nil)
        let barra = SoParaFrente()
        let kit = try await abrir()
        let opcoes = PyannoteDiarizationOptions(numberOfSpeakers: pessoas > 0 ? pessoas : nil)
        let r: DiarizationResult
        do {
            r = try await kit.diarize(audioArray: amostras, options: opcoes) { p in
                avisar("Separando as vozes", barra.passar(p.fractionCompleted))
            }
        } catch {
            await kit.unloadModels()
            throw error
        }
        await kit.unloadModels()
        CacheCompilacao.marcar("falantes")
        return r.segments.compactMap { s -> TrechoFalante? in
            guard let quem = s.speaker.speakerId else { return nil }
            return TrechoFalante(inicio: Double(s.startTime), fim: Double(s.endTime), pessoa: quem)
        }.sorted { $0.inicio < $1.inicio }
    }

    /// A impressão da voz de cada fala. O modelo olha 30 s por vez e aceita até 64 recortes dentro deles, então
    /// as falas seguidas vão juntas numa passada só.
    static func impressoes(_ amostras: [Float], _ falas: [(i: Double, f: Double)]) throws -> Vozes {
        let cpu = MLModelConfiguration(); cpu.computeUnits = .cpuOnly
        let neural = MLModelConfiguration(); neural.computeUnits = .cpuAndNeuralEngine
        let preparo = try MLModel(contentsOf: ModelosFalantes.preparoDaVoz, configuration: cpu)
        let modelo = try MLModel(contentsOf: ModelosFalantes.impressaoDaVoz, configuration: neural)
        guard let fm = modelo.modelDescription.inputDescriptionsByName["speaker_masks"]?.multiArrayConstraint?.shape.map({ $0.intValue }),
              let fo = preparo.modelDescription.inputDescriptionsByName["waveforms"]?.multiArrayConstraint?.shape.map({ $0.intValue }),
              fm.count == 3, fo.count == 2, fm[1] > 0, fm[2] > 0, fo[1] > 0 else {
            throw ErroApp("O modelo das vozes está num formato inesperado.")
        }
        let vagas = fm[1], quadros = fm[2], tamanho = fo[1]
        let janela = Double(tamanho) / 16000
        let uteis = falas.filter { $0.f - $0.i >= 0.3 }.sorted { $0.i < $1.i }
        var saida = Vozes()
        var k = 0
        while k < uteis.count {
            try Task.checkCancellation()
            let t0 = max(0, uteis[k].i - 0.1)
            var j = k + 1
            while j < uteis.count, j - k < vagas, uteis[j].f <= t0 + janela { j += 1 }
            let grupo = uteis[k..<j]
            try autoreleasepool {
                let onda = try MLMultiArray(shape: [1, NSNumber(value: tamanho)], dataType: .float16)
                onda.withUnsafeMutableBufferPointer(ofType: Float16.self) { p, _ in
                    let ini = Int(t0 * 16000)
                    for n in 0..<tamanho { p[n] = ini + n < amostras.count ? Float16(amostras[ini + n]) : 0 }
                }
                let recortes = try MLMultiArray(shape: [1, NSNumber(value: vagas), NSNumber(value: quadros)], dataType: .float16)
                recortes.withUnsafeMutableBufferPointer(ofType: Float16.self) { p, _ in
                    for n in 0..<(vagas * quadros) { p[n] = 0 }
                    for (n, f) in grupo.enumerated() {
                        let a = max(0, Int((f.i - t0) / janela * Double(quadros)))
                        let b = min(quadros, Int(((f.f - t0) / janela * Double(quadros)).rounded(.up)))
                        for q in a..<max(a, b) { p[n * quadros + q] = 1 }
                    }
                }
                let antes = try preparo.prediction(from: MLDictionaryFeatureProvider(dictionary: ["waveforms": MLFeatureValue(multiArray: onda)]))
                guard let espectro = antes.featureValue(for: "preprocessor_output_1")?.multiArrayValue else {
                    throw ErroApp("O modelo das vozes não devolveu o espectro.")
                }
                let r = try modelo.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                    "preprocessor_output_1": MLFeatureValue(multiArray: espectro),
                    "speaker_masks": MLFeatureValue(multiArray: recortes)]))
                guard let e = r.featureValue(for: "speaker_embeddings")?.multiArrayValue, e.shape.count == 3 else {
                    throw ErroApp("O modelo das vozes não devolveu a impressão da voz.")
                }
                for (n, f) in grupo.enumerated() {
                    if let v = Vozes.compactar(linha(e, n)) { saida.falas.append(Vozes.Fala(i: f.i, f: f.f, v: v)) }
                }
            }
            k = j
        }
        return saida
    }

    /// A linha `n` de uma saída [1, linhas, colunas] (o Neural Engine pode deixar espaço entre as linhas).
    private static func linha(_ m: MLMultiArray, _ n: Int) -> [Float] {
        let colunas = m.shape[2].intValue
        if m.dataType == .float16 {
            let passo1 = m.strides[1].intValue, passo2 = m.strides[2].intValue
            return m.withUnsafeBufferPointer(ofType: Float16.self) { p in
                (0..<colunas).map { Float(p[n * passo1 + $0 * passo2]) }
            }
        }
        return (0..<colunas).map { m[[0, NSNumber(value: n), NSNumber(value: $0)]].floatValue }
    }
}

/// Do áudio ao projeto marcado: separa as vozes, dá uma pessoa a cada palavra e guarda a impressão das vozes.
enum QuemFala {
    /// Acima disso o áudio não cabe na memória junto com os modelos.
    static let maximo = 3.0 * 3600

    /// pessoas: 0 = descobrir quantas são. porFrase: a transcrição não tem o tempo de cada palavra (nuvem).
    static func identificar(_ projeto: ProjetoLegenda, _ amostras: [Float], pessoas: Int, porFrase: Bool = false,
                            avisar: @escaping @Sendable (String, Double?) -> Void) async throws -> (projeto: ProjetoLegenda, vozes: Vozes) {
        let segundos = Double(amostras.count) / 16000
        guard segundos <= maximo else {
            throw ErroApp("O áudio passa de 3 horas e não cabe na memória do iPhone de uma vez.")
        }
        // áudio longo: solta o modelo de transcrição antes (carregar de novo depois leva segundos)
        if segundos > 1800 { await TranscritorLocal.shared.soltar() }
        let trechos = try await IdentificadorFalantes.shared.separar(amostras, pessoas: pessoas, avisar: avisar)
        try Task.checkCancellation()
        var novo = projeto
        guard novo.aplicarFalantes(trechos, porFrase: porFrase) > 0 else {
            throw ErroApp("Não encontrei vozes nesse áudio.")
        }
        guard novo.variosFalantes else { return (novo, Vozes()) }
        avisar("Comparando as vozes", nil)
        let ps = novo.palavras
        let falas = novo.falasParaVoz().map { (i: ps[$0.lowerBound].inicio, f: ps[$0.upperBound - 1].fim) }
        do {
            let vozes = try await Task.detached(priority: .userInitiated) {
                try IdentificadorFalantes.impressoes(amostras, falas)
            }.value
            novo.marcarDuvidas(vozes)
            return (novo, vozes)
        } catch {
            // sem as impressões a identificação vale do mesmo jeito; só não dá para "rever o resto"
            Diagnostico.log("impressão das vozes falhou: \(error.localizedDescription)")
            return (novo, Vozes())
        }
    }
}
