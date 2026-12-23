import Foundation
import CoreML
import WhisperKit
import SpeakerKit

/// Quem separa as vozes. O novo acerta mais, principalmente nas respostas curtas; o anterior fica de reserva (o novo falhou,
/// ou mais de 8 pessoas) e para comparar os dois na mesma gravação.
enum SeparadorVozes: String, CaseIterable, Identifiable {
    case novo, anterior
    var id: String { rawValue }
    var rotulo: String { self == .novo ? "Novo" : "Anterior" }
    var pronto: Bool { self == .novo ? ModeloNemotron.pronto : ModelosFalantes.prontos }
    /// Para a tela: o que a 1ª vez baixa.
    var avisoDeDownload: String { pronto ? "" : " A 1ª vez baixa \(self == .novo ? "102" : "11") MB." }
}

/// O modelo do separador novo (Nemotron.swift): 102 MB do Hugging Face, em Application Support/ModelosFalantes.
enum ModeloNemotron {
    private static let repo = HubApiWrapper.Repo(id: "FluidInference/nemotron-3-diarization-coreml")
    /// Versão fixa: se trocarem os arquivos lá, o app continua com os que foram conferidos.
    private static let versao = "25a90f97f254428d4b30374b76af9c74fdee8327"
    private static let modelo = "split/Nemotron3Diarizer_c128_split_w8a8.mlmodelc"
    /// O que baixa e o tamanho de cada um: download cortado no meio não passa por pronto.
    private static let arquivos: [(nome: String, bytes: Int)] = [
        (modelo + "/coremldata.bin", 605), (modelo + "/model.mil", 759_134), (modelo + "/weights/weight.bin", 99_249_792),
        ("learnable_sil_emb.bin", 2_048), ("pre_encode_proj_t.bin", 2_097_152),
    ]

    /// Uma vez só: criar o `HubApiWrapper` é caro e a tela pergunta `pronto` a toda hora.
    static let pasta: URL = HubApiWrapper(downloadBase: ModelosFalantes.raiz).localRepoLocation(repo)
    static var urlModelo: URL { pasta.appendingPathComponent(modelo) }

    static var pronto: Bool {
        arquivos.allSatisfy { a in
            (try? pasta.appendingPathComponent(a.nome).resourceValues(forKeys: [.fileSizeKey]))?.fileSize == a.bytes
        }
    }

    static func baixar(progresso: @escaping @Sendable (Double) -> Void) async throws {
        if pronto { return }
        let hub = HubApiWrapper(downloadBase: ModelosFalantes.raiz)
        // o pacote conta a barra por arquivo, não por tamanho: os pequenos vão antes, para ela andar com o grande
        let pequenos = [modelo + "/coremldata.bin", modelo + "/model.mil", modelo + "/analytics/*", "learnable_sil_emb.bin", "pre_encode_proj_t.bin"]
        do {
            _ = try await hub.snapshot(from: repo, revision: versao, matching: pequenos,
                                       progressHandler: { p in progresso(p.fractionCompleted * 0.03) })
            try Task.checkCancellation()
            _ = try await hub.snapshot(from: repo, revision: versao, matching: [modelo + "/weights/*"],
                                       progressHandler: { p in progresso(0.03 + p.fractionCompleted * 0.97) })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ErroApp("Não consegui baixar o modelo que separa as vozes (102 MB). Confira a internet e tente de novo. (\(error.localizedDescription))")
        }
        try Task.checkCancellation()
        guard pronto else { throw ErroApp("O modelo que separa as vozes veio incompleto. Tente de novo.") }
    }
}

/// Os modelos do separador anterior (pyannote, convertidos para o iPhone pela Argmax, que também faz o de transcrição). São
/// 11 MB, vêm do Hugging Face na 1ª vez e ficam em Application Support/ModelosFalantes, junto com o novo.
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

    static var prontos: Bool {
        let modelos = [separador.modelURL(baseURL: pasta).appendingPathComponent("SpeakerSegmenter.mlmodelc"),
                       impressao.modelURL(baseURL: pasta).appendingPathComponent("SpeakerEmbedder.mlmodelc"),
                       impressao.modelURL(baseURL: pasta).appendingPathComponent("SpeakerEmbedderPreprocessor.mlmodelc"),
                       agrupador.modelURL(baseURL: pasta).appendingPathComponent("PldaProjector.mlmodelc")]
        return modelos.allSatisfy { m in
            ["coremldata.bin", "model.mil", "weights/weight.bin"].allSatisfy {
                FileManager.default.fileExists(atPath: m.appendingPathComponent($0).path)
            }
        }
    }

    /// O novo e o anterior: é o que "Deixar o app pronto" baixa.
    static var todosProntos: Bool { ModeloNemotron.pronto && prontos }

    static func baixarTodos(progresso: @escaping @Sendable (Double) -> Void) async throws {
        try await ModeloNemotron.baixar { p in progresso(p * 0.9) }
        try await baixar { p in progresso(0.9 + p * 0.1) }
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

/// Se um modelo derrubar o app, não há erro para tratar: ele fecha. A marca diz qual estava rodando quando o app fechou com ele
/// na tela; o trabalho interrompido continua sem esse modelo, em vez de cair de novo no mesmo ponto.
enum QuedaNasVozes {
    enum Modelo: String { case separador, timbre }
    private static let chave = "vozes.rodando"

    static func marcar(_ m: Modelo?) {
        if let m, EstadoApp.shared.ativo { UserDefaults.standard.set(m.rawValue, forKey: chave) }
        else { UserDefaults.standard.removeObject(forKey: chave) }
    }

    /// Qual foi, uma vez só: na próxima ele é tentado de novo.
    static func daUltimaVez() -> Modelo? {
        defer { marcar(nil) }
        return UserDefaults.standard.string(forKey: chave).flatMap(Modelo.init)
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

    private static func novo(_ onde: MLComputeUnits) throws -> Nemotron {
        try Nemotron(modelo: ModeloNemotron.urlModelo, tabelas: ModeloNemotron.pasta, onde: onde)
    }

    private func abrir() async throws -> SpeakerKit {
        try await SpeakerKit(PyannoteConfig(modelFolder: ModelosFalantes.pasta.path, download: false, load: false,
                                            verbose: false, logLevel: .error))
    }

    /// Carrega uma vez e solta: o iOS guarda a compilação para o Neural Engine.
    func aquecer() async throws {
        /// Se o Neural Engine recusar, na hora de usar vai pelo processador: aqui basta que um dos dois abra.
        func abrirUmaVez(_ nome: String, _ abrir: (MLComputeUnits) throws -> Void) throws {
            do { try autoreleasepool { try abrir(.cpuAndNeuralEngine) } } catch {
                Diagnostico.log("\(nome) no Neural Engine: \(error.localizedDescription)")
                try autoreleasepool { try abrir(.cpuOnly) }
            }
        }
        if ModeloNemotron.pronto { try abrirUmaVez("separador novo") { _ = try Self.novo($0) } }
        if ModelosFalantes.prontos {
            let kit = try await abrir()
            try await kit.ensureModelsLoaded()
            await kit.unloadModels()
        }
        try abrirUmaVez("timbre") { _ = try ImpressaoVoz(onde: $0) }
        CacheCompilacao.marcar("falantes")
    }

    /// Quanto cada pessoa fala em cada instante. pessoas: 0 = descobrir quantas são. falas: onde há palavras, para conferir se
    /// o modelo novo ouviu alguma coisa. reserva: se o novo falhar, usa o anterior e diz por quê; sem ela, só avisa.
    func ouvir(_ amostras: [Float], pessoas: Int, falas: [(inicio: Double, fim: Double)], com separador: SeparadorVozes, reserva: Bool,
               avisar: @escaping @Sendable (String, Double?) -> Void) async throws
        -> (atividade: AtividadeVozes, separador: SeparadorVozes, aviso: String?) {
        var aviso: String?
        if separador == .novo && pessoas > Nemotron.pessoas {
            aviso = "O novo separa até \(Nemotron.pessoas) pessoas."
        } else if separador == .novo {
            let geracao = EstadoApp.shared.geracao
            do {
                let r = try await ouvirNovo(amostras, pessoas: pessoas, falas: falas, avisar: avisar)
                return (r.atividade, .novo, r.aviso)
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                // falhou porque o app saiu da tela: quem chamou espera voltar e refaz com o novo
                if !EstadoApp.shared.ativo || EstadoApp.shared.geracao != geracao { throw error }
                let motivo = Self.motivo(error)
                Diagnostico.log("separador novo falhou: \(motivo)")
                guard reserva else { throw ErroApp("O modelo novo falhou. Para usar o outro, escolha Anterior em “Modelo”. (\(motivo))") }
                aviso = "O novo falhou: \(motivo)"
            }
        }
        let trechos = try await separar(amostras, pessoas: pessoas, avisar: avisar)
        return (AtividadeVozes(trechos: trechos).soAsPrincipais(pessoas), .anterior, aviso)
    }

    private static func motivo(_ e: Error) -> String { (e as? LocalizedError)?.errorDescription ?? e.localizedDescription }

    /// O separador novo. Se o Neural Engine recusar, o processador faz a mesma conta, mais devagar.
    private func ouvirNovo(_ amostras: [Float], pessoas: Int, falas: [(inicio: Double, fim: Double)],
                           avisar: @escaping @Sendable (String, Double?) -> Void) async throws -> (atividade: AtividadeVozes, aviso: String?) {
        if !ModeloNemotron.pronto {
            let msg = "Baixando o modelo das vozes (só na primeira vez)"
            avisar(msg, 0)
            try await ModeloNemotron.baixar { p in avisar(msg, p) }
        }
        func rodar(_ onde: MLComputeUnits) throws -> AtividadeVozes {
            avisar("Abrindo o modelo das vozes", nil)
            let notas = try autoreleasepool { try Self.novo(onde).ouvir(amostras) { p in avisar("Separando as vozes", p) } }
            let a = AtividadeVozes(pessoas: Nemotron.pessoas, passo: Nemotron.passo, valores: notas).soAsPrincipais(pessoas)
            // onde há palavras tem de haver alguém falando; se quase nunca há, a conta saiu errada
            let ouvidas = falas.filter { f in a.parte(f.inicio, f.fim).reduce(0, +) > 0.3 }.count
            guard a.pessoas > 0, ouvidas * 5 >= falas.count * 2 else {
                throw ErroApp("ele só ouviu voz em \(ouvidas) de \(falas.count) palavras")
            }
            return a
        }
        let geracao = EstadoApp.shared.geracao
        QuedaNasVozes.marcar(.separador)
        defer { QuedaNasVozes.marcar(nil) }
        do { return (try rodar(.cpuAndNeuralEngine), nil) } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if !EstadoApp.shared.ativo || EstadoApp.shared.geracao != geracao { throw error }
            let motivo = Self.motivo(error)
            Diagnostico.log("separador novo no Neural Engine: \(motivo)")
            return (try rodar(.cpuOnly), "Foi pelo processador, mais devagar, porque o Neural Engine recusou. (\(motivo))")
        }
    }

    /// O separador anterior: "de tanto a tanto, fala a pessoa N".
    private func separar(_ amostras: [Float], pessoas: Int,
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
        return r.segments.compactMap { s -> TrechoFalante? in
            guard let quem = s.speaker.speakerId else { return nil }
            return TrechoFalante(inicio: Double(s.startTime), fim: Double(s.endTime), pessoa: quem)
        }.sorted { $0.inicio < $1.inicio }
    }
}

/// Do áudio ao projeto marcado: separa as vozes, confere frase por frase (Conferencia.swift) e guarda o timbre de cada uma.
enum QuemFala {
    /// Acima disso o áudio não cabe na memória junto com os modelos.
    static let maximo = 3.0 * 3600

    /// pessoas: 0 = descobrir quantas são. porFrase: a transcrição não tem o tempo de cada palavra (nuvem). canais: quem fala a
    /// cada instante, quando a gravação tem uma pessoa em cada canal. reserva: se o modelo novo falhar, usa o anterior. O que o
    /// projeto tiver de corrigido à mão fica.
    static func identificar(_ projeto: ProjetoLegenda, _ amostras: [Float], pessoas: Int, porFrase: Bool = false,
                            canais: Data? = nil, com separador: SeparadorVozes = .novo, reserva: Bool = true,
                            avisar: @escaping @Sendable (String, Double?) -> Void) async throws -> (projeto: ProjetoLegenda, vozes: Vozes) {
        let segundos = Double(amostras.count) / 16000
        guard segundos <= maximo else {
            throw ErroApp("O áudio passa de 3 horas e não cabe na memória do iPhone de uma vez.")
        }
        // áudio longo: solta o modelo de transcrição antes (carregar de novo depois leva segundos)
        if segundos > 1800 { await TranscritorLocal.shared.soltar() }
        let caiu = reserva ? QuedaNasVozes.daUltimaVez() : nil
        var vozes = Vozes()
        vozes.canais = canais
        let atividade: AtividadeVozes
        if let canais, pessoas == 0 || pessoas == 2 {
            atividade = CanaisSeparados.atividade(canais)
            vozes.separador = "canais"
        } else {
            let falas = projeto.palavras.map { (inicio: $0.inicio, fim: $0.fim) }
            let o = try await IdentificadorFalantes.shared.ouvir(amostras, pessoas: pessoas, falas: falas,
                                                                com: caiu == .separador ? .anterior : separador, reserva: reserva, avisar: avisar)
            atividade = o.atividade
            vozes.separador = o.separador.rawValue
            vozes.aviso = caiu == .separador ? "Na última vez o app fechou enquanto o novo rodava." : o.aviso
        }
        try Task.checkCancellation()
        guard atividade.pessoas > 0 else { throw ErroApp("Não encontrei vozes nesse áudio.") }

        avisar("Conferindo frase por frase", 0)
        let pecas = projeto.pecasDeFala(atividade, porFrase: porFrase)
        var timbres = [[Float]?](repeating: nil, count: pecas.count)
        // sem o timbre vale o que o separador ouviu; não dá para conferir nem rever, e a tela diz isso
        if caiu == .timbre {
            vozes.semConferencia = "na última vez o app fechou nessa hora"
        } else {
            QuedaNasVozes.marcar(.timbre)
            defer { QuedaNasVozes.marcar(nil) }
            do {
                timbres = try ImpressaoVoz.tirar(amostras, pecas.map { ($0.inicio, $0.fim) }) { p in avisar("Conferindo frase por frase", p) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                vozes.semConferencia = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                Diagnostico.log("timbre das vozes falhou: \(error.localizedDescription)")
            }
        }
        let novo = projeto.comFalantes(atividade, pecas, timbres, pedidas: pessoas)
        vozes.falas = zip(pecas, timbres).compactMap { p, v in
            v.flatMap(Vozes.compactar).map { Vozes.Fala(i: p.inicio, f: p.fim, v: $0) }
        }
        return (novo, vozes)
    }
}
