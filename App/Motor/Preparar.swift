import BackgroundTasks
import Foundation
import CoreML
import Observation
import UIKit

/// Chave do cache de compilação do iOS: muda quando o cache deixa de valer
/// (app instalado/atualizado — a pasta do app muda a cada instalação — ou outra versão do iOS).
/// O que se perde é a compilação para o Neural Engine e a GPU, nunca o download. Guardar o modelo fora do app não
/// evita: quem testou com a pasta compartilhada (o caminho não muda) teve de compilar de novo do mesmo jeito, e a
/// Apple recomenda refazer em segundo plano depois de cada atualização. É o que `Preparacao` faz sozinha.
enum CacheCompilacao {
    static func chave(_ nome: String) -> String {
        [nome, Bundle.main.bundleURL.path, ProcessInfo.processInfo.operatingSystemVersionString].joined(separator: "|")
    }
    static func feito(_ nome: String) -> Bool {
        UserDefaults.standard.string(forKey: "compilado." + nome) == chave(nome)
    }
    static func marcar(_ nome: String) {
        UserDefaults.standard.set(chave(nome), forKey: "compilado." + nome)
    }
}

/// Ajustes › "Deixar o app pronto": baixa e compila de antemão o que o app usa no iPhone,
/// para o primeiro trabalho não esperar minutos.
@MainActor
@Observable
final class Preparacao {
    static let shared = Preparacao()

    enum Parte: String, CaseIterable, Identifiable {
        case transcricao, falantes, vozProcessador, vozGPU, corte, alinhador, clonagem
        var id: String { rawValue }
        /// "Preparar tudo" deixa de fora o que ainda é teste.
        static var principais: [Parte] { allCases.filter { $0 != .clonagem } }
    }

    struct Andamento: Equatable { var mensagem: String; var fracao: Double? }

    private(set) var andamento: [Parte: Andamento] = [:]
    private(set) var erro: [Parte: String] = [:]
    private(set) var ocupado = false
    /// Refazendo sozinho o que uma atualização jogou fora (a faixa no alto avisa).
    private(set) var automatica = false
    /// muda a cada preparação: faz a tela reler o estado do disco
    private(set) var versao = 0

    func titulo(_ p: Parte) -> String {
        switch p {
        case .transcricao: return "Transcrição: " + (TranscritorLocal.modelos.first { $0.id == modeloTranscricao }?.nome ?? "modelo")
        case .falantes: return "Quem fala: separação das vozes"
        case .vozProcessador: return "Tratar voz: modelos do processador"
        case .vozGPU: return "Tratar voz: modelos da GPU"
        case .corte: return "Corte automático: CrisperWhisper"
        case .alinhador: return "Corte automático: alinhador"
        case .clonagem: return "Clonagem de voz (teste): Chatterbox"
        }
    }

    func detalhe(_ p: Parte) -> String {
        switch p {
        case .transcricao: return "Baixa ~630 MB e compila para o Neural Engine (3 a 4 min)"
        case .falantes: return "Baixa 113 MB e compila para o Neural Engine"
        case .vozProcessador: return "Baixa 290 MB"
        case .vozGPU: return "Baixa 290 MB, monta e prepara na GPU (1 a 2 min)"
        case .corte: return "Baixa 1,2 GB e prepara na GPU (o que foi dito, palavra por palavra)"
        case .alinhador: return "Baixa 1,2 GB (onde cada palavra começa e termina)"
        case .clonagem: return "Baixa 1,6 GB e prepara para este iPhone (alguns minutos)"
        }
    }

    var modeloTranscricao: String {
        UserDefaults.standard.string(forKey: "modeloLocal") ?? TranscritorLocal.modeloPadrao
    }

    enum Estado { case pronto, falta(String) }

    func estado(_ p: Parte) -> Estado {
        _ = versao
        switch p {
        case .transcricao:
            if TranscritorLocal.pastaDoModelo(modeloTranscricao) == nil { return .falta("Não baixado") }
            return TranscritorLocal.compilado(modeloTranscricao) ? .pronto : .falta("Baixado; falta compilar")
        case .falantes:
            if !ModelosFalantes.todosProntos {
                return .falta(ModelosFalantes.prontos ? "Falta baixar o modelo novo"
                              : ModeloNemotron.pronto ? "Falta baixar o modelo anterior" : "Não baixado")
            }
            return CacheCompilacao.feito("falantes") ? .pronto : .falta("Baixado; falta compilar")
        case .vozProcessador:
            return ModelosVoz.prontos ? .pronto : .falta("Não baixado")
        case .vozGPU:
            if !ModelosCoreML.prontos { return .falta("Não baixado") }
            return ModelosCoreML.aquecidos ? .pronto : .falta("Baixado; falta preparar na GPU")
        case .corte:
            if !ModeloCrisper.pronto { return .falta("Não baixado") }
            return CacheCompilacao.feito("crisper-gpu") ? .pronto : .falta("Baixado; falta preparar na GPU")
        case .alinhador:
            return ModeloAlinhador.pronto ? .pronto : .falta("Não baixado")
        case .clonagem:
            if !ModeloChatterbox.pronto { return .falta("Não baixado") }
            return ModeloChatterbox.temCompilado ? .pronto : .falta("Baixado; falta preparar")
        }
    }

    @ObservationIgnored private var cacheEspaco: [Parte: Int64] = [:]
    @ObservationIgnored private var versaoDoCache = -1

    /// Relê do disco o que está baixado (a tela chama ao aparecer).
    func recarregar() { versao += 1 }

    /// Espaço que a parte ocupa no iPhone (0 = nada baixado). Lido do disco só quando algo muda.
    func espaco(_ p: Parte) -> Int64 {
        if versaoDoCache != versao {
            versaoDoCache = versao
            cacheEspaco = Dictionary(uniqueKeysWithValues: Parte.allCases.map { ($0, Self.medir($0)) })
        }
        return cacheEspaco[p] ?? 0
    }

    private static func medir(_ p: Parte) -> Int64 {
        switch p {
        case .transcricao: return TranscritorLocal.tamanhoEmDisco()
        case .falantes: return ModelosFalantes.tamanhoEmDisco()
        case .vozProcessador: return ModelosVoz.tamanhoEmDisco()
        case .vozGPU: return ModelosCoreML.tamanhoEmDisco()
        case .corte: return ModeloCrisper.tamanhoEmDisco()
        case .alinhador: return ModeloAlinhador.tamanhoEmDisco()
        case .clonagem: return ModeloChatterbox.tamanhoEmDisco()
        }
    }

    var espacoTotal: Int64 { Parte.allCases.reduce(0) { $0 + espaco($1) } }

    /// Apaga o que a parte baixou (a tela pergunta "Tem certeza?" antes).
    func apagar(_ p: Parte) async {
        guard !ocupado else { return }
        switch p {
        case .transcricao: await TranscritorLocal.shared.apagarModelos()
        case .falantes: ModelosFalantes.apagar()
        case .vozProcessador: ModelosVoz.apagar()
        case .vozGPU: ModelosCoreML.apagar()
        case .corte: ModeloCrisper.apagar()
        case .alinhador: ModeloAlinhador.apagar()
        case .clonagem: ModeloChatterbox.apagar()
        }
        erro[p] = nil
        versao += 1
    }

    func pronto(_ p: Parte) -> Bool { if case .pronto = estado(p) { return true }; return false }
    var tudoPronto: Bool { Parte.principais.allSatisfy { pronto($0) } }

    func preparar(_ partes: [Parte], estudio: Estudio? = nil, sozinho: Bool = false) {
        guard !ocupado else { return }
        ocupado = true
        automatica = sozinho
        UIApplication.shared.isIdleTimerDisabled = true
        Task { @MainActor in
            for p in partes where !pronto(p) {
                erro[p] = nil
                // entra na fila dos trabalhos pesados (carregar modelos junto com um trabalho estoura a memória). A
                // vez é por parte: um trabalho seu que chegar no meio passa na frente das que faltam.
                let dono = UUID()
                try? await estudio?.aguardarVezDoEditor(dono) { pos in
                    self.andamento[p] = Andamento(mensagem: pos <= 1 ? "Na fila: começa quando o trabalho atual terminar"
                                                                     : "Na fila (\(pos)º)", fracao: nil)
                }
                defer { estudio?.liberarVezDoEditor(dono) }
                guard !pronto(p) else { andamento[p] = nil; continue }      // o trabalho que passou na frente já preparou
                andamento[p] = Andamento(mensagem: "Começando", fracao: nil)
                let geracao = EstadoApp.shared.geracao
                if sozinho { Self.contarTentativa(p) }
                do {
                    try await executar(p)
                } catch {
                    // o app saiu da tela no meio (a GPU não trabalha em segundo plano): não é erro, refaz ao voltar
                    let saiu = !EstadoApp.shared.ativo || EstadoApp.shared.geracao != geracao
                    if !(sozinho && saiu) { erro[p] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                }
                Self.zerarTentativas(p)
                andamento[p] = nil
                versao += 1
                if sozinho && !EstadoApp.shared.ativo { break }
            }
            ocupado = false
            automatica = false
            if let estudio { estudio.atualizarTela() } else { UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    // MARK: depois de uma atualização

    /// Ajustes › "Refazer sozinho depois de atualizar" (ligado por padrão).
    static var refazSozinho: Bool { UserDefaults.standard.object(forKey: "refazerSozinho") as? Bool ?? true }

    /// Já baixadas, mas sem a compilação: é o que uma atualização do app ou do iOS deixa.
    var aRefazer: [Parte] {
        [Parte.transcricao, .falantes, .vozGPU, .corte].filter { p in
            switch p {
            case .transcricao: return TranscritorLocal.pastaDoModelo(modeloTranscricao) != nil && !pronto(p)
            case .falantes: return ModelosFalantes.todosProntos && !pronto(p)
            case .vozGPU: return ModelosCoreML.prontos && !pronto(p)
            case .corte: return ModeloCrisper.pronto && !pronto(p)
            default: return false
            }
        }
    }

    // Se um modelo derrubar o app ao carregar, refazer sozinho o derrubaria de novo a cada abertura. Conta as vezes em que
    // começou e não chegou ao fim (nesta versão do app e do iOS).
    private static func chaveTentativas(_ p: Parte) -> String { "refazerTentativas." + p.rawValue }

    private static func tentativas(_ p: Parte) -> Int {
        let d = UserDefaults.standard.dictionary(forKey: chaveTentativas(p))
        guard let d, d["chave"] as? String == CacheCompilacao.chave(p.rawValue) else { return 0 }
        return d["vezes"] as? Int ?? 0
    }

    private static func contarTentativa(_ p: Parte) {
        let d: [String: Any] = ["chave": CacheCompilacao.chave(p.rawValue), "vezes": tentativas(p) + 1]
        UserDefaults.standard.set(d, forKey: chaveTentativas(p))
    }

    private static func zerarTentativas(_ p: Parte) { UserDefaults.standard.removeObject(forKey: chaveTentativas(p)) }

    /// O app saiu da tela no meio: não foi queda, então não conta como tentativa.
    func saiuDaTela() { for p in Parte.allCases where andamento[p] != nil { Self.zerarTentativas(p) } }

    @ObservationIgnored private var espera: Task<Void, Never>?

    /// O app abriu ou voltou para a tela: se uma atualização jogou a compilação fora, refaz sem você precisar ir em
    /// Ajustes. Espera alguns segundos e só começa com o app parado, para não atrasar o que você veio fazer.
    func conferir(_ estudio: Estudio) {
        espera?.cancel()
        guard Self.refazSozinho, !ocupado, !ProcessInfo.processInfo.isLowPowerModeEnabled, !aRefazer.isEmpty else { return }
        espera = Task { @MainActor in
            repeat {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled || !EstadoApp.shared.ativo { return }
            } while estudio.entrada != nil || estudio.editoresAbertos > 0 || estudio.processandoLocal || estudio.editorNaVez
                || CopiaEmCurso.shared.rodando
            // a que deu erro, ou que fechou o app duas vezes, espera você tocar em Preparar
            let partes = aRefazer.filter { erro[$0] == nil && Self.tentativas($0) < 2 }
            if !partes.isEmpty { preparar(partes, estudio: estudio, sozinho: true) }
        }
    }

    /// Com o app fechado, de madrugada: só o que roda no Neural Engine (a GPU não trabalha em segundo plano).
    fileprivate func refazerNoFundo() async -> Bool {
        guard Self.refazSozinho, !ocupado else { return false }
        ocupado = true
        defer { ocupado = false; versao += 1 }
        do {
            for p in aRefazer {
                switch p {
                case .transcricao: try await TranscritorLocal.shared.compilarNoFundo(modeloTranscricao)
                case .falantes: try await IdentificadorFalantes.shared.aquecer()
                default: continue
                }
            }
            return true
        } catch { return false }
    }

    private func executar(_ p: Parte) async throws {
        let avisar: @Sendable (String, Double?) -> Void = { msg, f in
            Task { @MainActor in self.andamento[p] = Andamento(mensagem: msg, fracao: f) }
        }
        switch p {
        case .transcricao:
            try await TranscritorLocal.shared.prepararDeAntemao(modeloTranscricao, avisar: avisar)
        case .falantes:
            try await ModelosFalantes.baixarTodos { f in avisar("Baixando", f) }
            avisar("Compilando para o Neural Engine", nil)
            try await IdentificadorFalantes.shared.aquecer()
        case .vozProcessador:
            try await ModelosVoz.baixar { f in avisar("Baixando", f) }
        case .vozGPU:
            try await ModelosCoreML.preparar(progresso: avisar)
            avisar("Preparando na GPU", nil)
            try await Task.detached(priority: .userInitiated) { try ModelosCoreML.aquecer() }.value
        case .corte:
            if !ModeloCrisper.pronto {
                try await ModeloCrisper.baixar(nome: "o CrisperWhisper") { f, msg in avisar(msg, f) }
            }
            avisar("Preparando na GPU (alguns minutos na 1ª vez)", nil)
            let pasta = ModeloCrisper.pasta
            try await Task.detached(priority: .userInitiated) {
                _ = try CrisperTranscritor(pasta: pasta, onde: .gpu)      // carrega uma vez e solta
            }.value
            CacheCompilacao.marcar("crisper-gpu")
        case .alinhador:
            try await ModeloCrisper.baixar(de: ModeloAlinhador.base, para: ModeloAlinhador.pasta,
                                           nome: "o alinhador") { f, msg in avisar(msg, f) }
        case .clonagem:
            if !ModeloChatterbox.pronto {
                try await ModeloCrisper.baixar(de: ModeloChatterbox.base, para: ModeloChatterbox.pasta, nome: "o Chatterbox",
                                               pular: ModeloChatterbox.temCompilado ? "T3.mlpackage/" : nil) { f, msg in avisar(msg, f) }
            }
            avisar("Preparando para este iPhone", nil)
            _ = try await ModeloChatterbox.compilarSePreciso()
        }
    }
}

/// O app deixa um pedido com o sistema para acordar com o iPhone parado na tomada (em geral de madrugada) e recompilar
/// o que uma atualização jogou fora, sem precisar ser aberto. Quem decide a hora é o iOS. Se você abrir o app antes,
/// `conferir` faz o mesmo.
@MainActor
enum PreparoNoturno {
    private static let identificador = "com.gtm.estudio.preparar"       // também em project.yml

    /// Precisa ser chamado antes de o app terminar de abrir.
    static func registrar() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identificador, using: .main) { tarefa in
            Task { @MainActor in atender(tarefa) }
        }
    }

    private static func atender(_ tarefa: BGTask) {
        agendar()                                       // o pedido foi gasto: já deixa o próximo
        var encerrada = false
        func encerrar(_ ok: Bool) {
            guard !encerrada else { return }
            encerrada = true
            tarefa.setTaskCompleted(success: ok)
        }
        let trabalho = Task { @MainActor in encerrar(await Preparacao.shared.refazerNoFundo()) }
        // acabou o tempo: o que já foi compilado fica guardado e o resto continua na próxima
        tarefa.expirationHandler = {
            trabalho.cancel()
            Task { @MainActor in encerrar(false) }
        }
    }

    /// Um pedido por vez: agendar de novo troca o anterior.
    static func agendar() {
        guard Preparacao.refazSozinho else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identificador); return }
        let r = BGProcessingTaskRequest(identifier: identificador)
        r.requiresExternalPower = true
        r.requiresNetworkConnectivity = false
        try? BGTaskScheduler.shared.submit(r)
    }
}

extension ModelosCoreML {
    /// Já carregados na GPU uma vez desde a última instalação (o iOS guarda a preparação).
    static var aquecidos: Bool { prontos && pacotes.allSatisfy { CacheCompilacao.feito("voz-gpu-" + $0.nome) } }

    /// Carrega cada modelo na GPU uma vez, com a mesma configuração do tratamento, e solta.
    static func aquecer() throws {
        for p in pacotes {
            try autoreleasepool {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .cpuAndGPU
                cfg.allowLowPrecisionAccumulationOnGPU = false
                _ = try MLModel(contentsOf: compilado(p.nome), configuration: cfg)
            }
            CacheCompilacao.marcar("voz-gpu-" + p.nome)
        }
    }
}
