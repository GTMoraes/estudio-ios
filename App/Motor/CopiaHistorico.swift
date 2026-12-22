import Foundation
import Observation
import UIKit

/// Cópia do histórico numa pasta escolhida por você no app Arquivos: a lista, os arquivos prontos, os projetos de
/// legenda, quem fala, os estilos, as fontes e os ajustes. Serve para guardar fora do app e para levar tudo a outra
/// instalação do Estúdio. Senhas e chaves não vão: elas ficam no Keychain do iPhone.
enum CopiaHistorico {
    struct Arquivo: Codable { var caminho: String; var bytes: Int64 }

    /// `estudio.json`, gravado por último: sem ele a cópia não está completa.
    struct Manifesto: Codable {
        var formato = 1
        var criada: Date
        var versao: String               // do app que fez a cópia
        var itens: Int
        var arquivos: [Arquivo]
        var bytes: Int64 { arquivos.reduce(0) { $0 + $1.bytes } }
    }

    static let formato = 1
    private static let nomeManifesto = "estudio.json"
    private static let nomeLista = "historico.json"
    private static let nomeAjustes = "Ajustes/ajustes.plist"
    private static let presets = ["meus-presets.json", "meus-presets-imagem.json"]

    private static var documentos: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private static var apoio: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }

    /// Onde ficam os modelos baixados (o nome é o da pasta dentro de "Modelos", na cópia).
    private static var pastasDeModelos: [(nome: String, pasta: URL)] {
        [("Transcricao", apoio.appendingPathComponent("Modelos")), ("Voz", apoio.appendingPathComponent("modelos-voz")),
         ("Falantes", apoio.appendingPathComponent("ModelosFalantes")), ("CrisperWhisper", documentos.appendingPathComponent("CrisperWhisper")),
         ("Alinhador", documentos.appendingPathComponent("Alinhador")), ("Chatterbox", documentos.appendingPathComponent("Chatterbox"))]
    }

    /// Ajustes que vão na cópia (nada de senha nem chave).
    private static func ehAjuste(_ chave: String) -> Bool {
        ["idioma", "modeloLocal", "nuvemPorPadrao", "originaisDias", "vozAcelerador", "ultimasOpcoesImagem", "driveEmLista",
         "refazerSozinho", EstilosSalvos.chaveGuardada].contains(chave) || chave.hasPrefix("padraoNome.")
    }

    // MARK: o que vai

    struct Origem { var caminho: String; var arquivo: URL; var bytes: Int64 }

    /// Os arquivos de uma pasta, com o caminho que terão na cópia.
    private static func arquivos(_ pasta: URL, como nome: String, so filtro: (String) -> Bool = { _ in true }) -> [Origem] {
        guard let e = FileManager.default.enumerator(atPath: pasta.path) else { return [] }
        var saida: [Origem] = []
        while let rel = e.nextObject() as? String {
            guard e.fileAttributes?[.type] as? FileAttributeType == .typeRegular, filtro(rel) else { continue }
            let bytes = (e.fileAttributes?[.size] as? NSNumber)?.int64Value ?? 0
            saida.append(Origem(caminho: nome + "/" + rel, arquivo: pasta.appendingPathComponent(rel), bytes: bytes))
        }
        return saida
    }

    /// originais: os vídeos guardados para editar a legenda de novo (os projetos vão sempre).
    static func listar(_ itens: [Item], originais: Bool, modelos: Bool) -> [Origem] {
        var l: [Origem] = []
        for i in itens {
            let id = i.id.uuidString
            l += arquivos(i.pasta, como: "Resultados/" + id)
            l += arquivos(Originais.pasta(i.id), como: "Originais/" + id) { originais || $0.hasSuffix(".json") }
            l += arquivos(Falas.pasta(i.id), como: "Falas/" + id)
        }
        l += arquivos(Fontes.pasta, como: "Fontes")
        for n in presets {
            let u = apoio.appendingPathComponent(n)
            if let b = ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.int64Value {
                l.append(Origem(caminho: "Ajustes/" + n, arquivo: u, bytes: b))
            }
        }
        if modelos { for m in pastasDeModelos { l += arquivos(m.pasta, como: "Modelos/" + m.nome) } }
        return l
    }

    struct Tamanhos: Equatable { var historico: Int64 = 0; var originais: Int64 = 0; var modelos: Int64 = 0 }

    static func medir(_ itens: [Item]) -> Tamanhos {
        let tudo = listar(itens, originais: true, modelos: true)
        var t = Tamanhos()
        for o in tudo {
            if o.caminho.hasPrefix("Modelos/") { t.modelos += o.bytes }
            else if o.caminho.hasPrefix("Originais/") && !o.caminho.hasSuffix(".json") { t.originais += o.bytes }
            else { t.historico += o.bytes }
        }
        return t
    }

    // MARK: exportar

    struct Feita { var pasta: String; var itens: Int; var arquivos: Int; var bytes: Int64 }

    /// Copia tudo para uma pasta nova dentro de `destino` e confere o tamanho de cada arquivo gravado.
    static func exportar(_ itens: [Item], para destino: URL, originais: Bool, modelos: Bool,
                         andamento: @escaping @Sendable (Double) -> Void) throws -> Feita {
        let fm = FileManager.default
        let acesso = destino.startAccessingSecurityScopedResource()
        defer { if acesso { destino.stopAccessingSecurityScopedResource() } }
        guard !dentroDoApp(destino) else {
            throw ErroApp("Essa pasta fica dentro do Estúdio: se o app for apagado, a cópia vai junto. Escolha ou crie uma pasta fora dele.")
        }
        let prontos = itens.filter { $0.estado != .processando }
        let lista = listar(prontos, originais: originais, modelos: modelos)
        let total = Double(max(1, lista.reduce(Int64(0)) { $0 + $1.bytes }))
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH'h'mm"
        let pasta = Nuvem.semColisao(destino.appendingPathComponent("Cópia do Estúdio " + fmt.string(from: Date()), isDirectory: true))
        do {
            try fm.createDirectory(at: pasta, withIntermediateDirectories: true)
            var feitos: Int64 = 0
            var gravados: [Arquivo] = []
            for o in lista {
                try Task.checkCancellation()
                // some no meio do caminho (um item apagado enquanto copia): segue sem ele
                guard fm.fileExists(atPath: o.arquivo.path) else { continue }
                let alvo = pasta.appendingPathComponent(o.caminho)
                try fm.createDirectory(at: alvo.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: o.arquivo, to: alvo)
                let b = tamanho(alvo)
                guard b == tamanho(o.arquivo) else { throw ErroApp("“\((o.caminho as NSString).lastPathComponent)” não foi gravado inteiro. Confira o espaço livre e tente de novo.") }
                gravados.append(Arquivo(caminho: o.caminho, bytes: b))
                feitos += o.bytes
                andamento(min(1, Double(feitos) / total))
            }
            let ajustes = UserDefaults.standard.dictionaryRepresentation().filter { ehAjuste($0.key) }
            try fm.createDirectory(at: pasta.appendingPathComponent("Ajustes"), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ajustes, format: .xml, options: 0)
                .write(to: pasta.appendingPathComponent(nomeAjustes))
            try JSONEncoder().encode(prontos).write(to: pasta.appendingPathComponent(nomeLista))
            let versao = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let m = Manifesto(criada: Date(), versao: versao, itens: prontos.count, arquivos: gravados)
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            try enc.encode(m).write(to: pasta.appendingPathComponent(nomeManifesto))
            // relê o que ficou gravado: só conta como cópia se abrir de novo
            guard try abrir(pasta).itens.count == prontos.count else { throw ErroApp("A lista da cópia não foi gravada inteira. Tente de novo.") }
            return Feita(pasta: pasta.lastPathComponent, itens: prontos.count, arquivos: gravados.count, bytes: m.bytes)
        } catch {
            try? fm.removeItem(at: pasta)                 // cancelada ou pela metade: não fica uma cópia incompleta
            throw error
        }
    }

    private static func tamanho(_ u: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.int64Value ?? -1
    }

    private static func dentroDoApp(_ u: URL) -> Bool {
        let raiz = documentos.resolvingSymlinksInPath().path
        let p = u.resolvingSymlinksInPath().path
        return p == raiz || p.hasPrefix(raiz + "/")
    }

    // MARK: importar

    struct Aberta { var pasta: URL; var manifesto: Manifesto; var itens: [Item]; var temModelos: Bool }

    /// Abre a cópia: a pasta dela ou uma pasta que tenha cópias dentro (vale a mais nova).
    static func examinar(_ escolhida: URL) throws -> Aberta {
        let acesso = escolhida.startAccessingSecurityScopedResource()
        defer { if acesso { escolhida.stopAccessingSecurityScopedResource() } }
        if FileManager.default.fileExists(atPath: escolhida.appendingPathComponent(nomeManifesto).path) { return try abrir(escolhida) }
        let dentro = ((try? FileManager.default.contentsOfDirectory(at: escolhida, includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(nomeManifesto).path) }
        guard let a = dentro.compactMap({ try? abrir($0) }).max(by: { $0.manifesto.criada < $1.manifesto.criada }) else {
            throw ErroApp("Não achei uma cópia do Estúdio nessa pasta. Escolha a pasta “Cópia do Estúdio …”.")
        }
        return a
    }

    private static func abrir(_ pasta: URL) throws -> Aberta {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let m: Manifesto
        do { m = try dec.decode(Manifesto.self, from: lerDados(pasta.appendingPathComponent(nomeManifesto))) }
        catch { throw ErroApp("Não consegui ler esta cópia (estudio.json).") }
        guard m.formato <= formato, let itens = try? JSONDecoder().decode([Item].self, from: lerDados(pasta.appendingPathComponent(nomeLista))) else {
            throw ErroApp("Esta cópia foi feita por uma versão mais nova do Estúdio. Atualize o app e tente de novo.")
        }
        return Aberta(pasta: pasta, manifesto: m, itens: itens, temModelos: m.arquivos.contains { $0.caminho.hasPrefix("Modelos/") })
    }

    /// faltaram: arquivos que não estão na cópia. deFora: itens com um arquivo que está lá, mas não pôde ser lido agora.
    struct Trazida { var itens: [Item]; var faltaram: Int; var deFora: Int }

    /// Traz os itens que ainda não estão aqui, com os arquivos deles, e completa estilos, presets, fontes, ajustes e
    /// modelos que faltam. Nada do que já existe é trocado.
    static func importar(_ a: Aberta, escolhida: URL, jaTem: Set<UUID>,
                         andamento: @escaping @Sendable (Double) -> Void) throws -> Trazida {
        let fm = FileManager.default
        let acesso = escolhida.startAccessingSecurityScopedResource()
        defer { if acesso { escolhida.stopAccessingSecurityScopedResource() } }
        var novos = a.itens.filter { !jaTem.contains($0.id) }
        let ids = Set(novos.map { $0.id.uuidString })
        let modelos = Dictionary(uniqueKeysWithValues: pastasDeModelos.map { ($0.nome, $0.pasta) })

        // para onde vai cada arquivo (nil = não precisa vir)
        func alvo(_ caminho: String) -> URL? {
            let p = caminho.split(separator: "/", maxSplits: 2).map(String.init)
            // caminho estranho (cópia mexida à mão) nunca sai das pastas do app
            guard p.count >= 2, !caminho.split(separator: "/").contains("..") else { return nil }
            switch p[0] {
            case "Resultados", "Originais", "Falas":
                guard p.count == 3, ids.contains(p[1]) else { return nil }
                let raiz = p[0] == "Resultados" ? Historico.pastaResultados : p[0] == "Originais" ? Originais.raiz : Falas.raiz
                return raiz.appendingPathComponent(p[1], isDirectory: true).appendingPathComponent(p[2])
            case "Modelos":
                guard p.count == 3, let raiz = modelos[p[1]] else { return nil }
                let u = raiz.appendingPathComponent(p[2])
                return fm.fileExists(atPath: u.path) ? nil : u
            default:
                return nil                                    // fontes, presets e ajustes entram depois, um a um
            }
        }
        let lista = a.manifesto.arquivos.compactMap { x in alvo(x.caminho).map { (x, $0) } }
        let total = Double(max(1, lista.reduce(Int64(0)) { $0 + $1.0.bytes }))
        var feitos: Int64 = 0
        var faltaram = 0
        var comFalha = Set<String>()
        var gravados: [URL] = []
        do {
            for (x, destino) in lista {
                try Task.checkCancellation()
                let partes = x.caminho.split(separator: "/").map(String.init)
                let dono = partes.count > 2 && ids.contains(partes[1]) ? partes[1] : nil        // nil = modelo
                if let dono, comFalha.contains(dono) { feitos += x.bytes; continue }
                do {
                    try fm.createDirectory(at: destino.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: destino.path) { try fm.removeItem(at: destino) }     // sobra de uma importação interrompida
                    try trazer(a.pasta.appendingPathComponent(x.caminho), para: destino)
                    gravados.append(destino)
                } catch let e as CocoaError where e.code == .fileWriteOutOfSpace {
                    throw ErroApp("Não há espaço livre no iPhone para trazer a cópia inteira.")
                } catch {
                    // cópia no iCloud sem internet, por exemplo
                    if let dono, fm.fileExists(atPath: a.pasta.appendingPathComponent(x.caminho).path) { comFalha.insert(dono) }
                    else { faltaram += 1 }
                }
                feitos += x.bytes
                andamento(min(1, Double(feitos) / total))
            }
        } catch {
            gravados.forEach { try? fm.removeItem(at: $0) }          // cancelada: não deixa arquivos sem dono
            throw error
        }
        // entrando pela metade, o item já constaria aqui e o que falta nunca mais viria
        novos.removeAll { comFalha.contains($0.id.uuidString) }
        for id in comFalha {
            for raiz in [Historico.pastaResultados, Originais.raiz, Falas.raiz] {
                try? fm.removeItem(at: raiz.appendingPathComponent(id, isDirectory: true))
            }
        }
        for x in a.manifesto.arquivos where x.caminho.hasPrefix("Fontes/") {
            let u = a.pasta.appendingPathComponent(x.caminho)
            if !fm.fileExists(atPath: Fontes.pasta.appendingPathComponent(u.lastPathComponent).path) { _ = try? Fontes.importar(u) }
        }
        if let d = try? lerDados(a.pasta.appendingPathComponent(nomeAjustes)),
           let ajustes = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] {
            for (k, v) in ajustes where ehAjuste(k) {
                if k == EstilosSalvos.chaveGuardada, let estilos = v as? Data { EstilosSalvos.juntar(estilos) }
                else if UserDefaults.standard.object(forKey: k) == nil { UserDefaults.standard.set(v, forKey: k) }
            }
        }
        for k in novos.indices where novos[k].estado == .erro && novos[k].retomada != nil {
            novos[k].retomada = nil                                  // a entrada de um trabalho interrompido não vai na cópia
            novos[k].mensagem = "Interrompido antes da cópia. Envie de novo."
        }
        return Trazida(itens: novos, faltaram: faltaram, deFora: comFalha.count)
    }

    /// Os presets de conversão e de imagem da cópia (as listas vivem na memória do app: quem junta é a tela).
    static func presetsDaCopia(_ a: Aberta, escolhida: URL) -> (video: Data?, imagem: Data?) {
        let acesso = escolhida.startAccessingSecurityScopedResource()
        defer { if acesso { escolhida.stopAccessingSecurityScopedResource() } }
        func ler(_ n: String) -> Data? { try? lerDados(a.pasta.appendingPathComponent("Ajustes/" + n)) }
        return (ler(presets[0]), ler(presets[1]))
    }

    // O coordenador baixa o arquivo quando a cópia está no iCloud e ele ainda não está no iPhone.

    private static func trazer(_ u: URL, para alvo: URL) throws {
        var e1: NSError?
        var e2: Error?
        NSFileCoordinator().coordinate(readingItemAt: u, options: .withoutChanges, error: &e1) { lido in
            do { try FileManager.default.copyItem(at: lido, to: alvo) } catch { e2 = error }
        }
        if let e = e2 ?? e1 { throw e }
    }

    private static func lerDados(_ u: URL) throws -> Data {
        var e1: NSError?
        var r: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: u, options: .withoutChanges, error: &e1) { lido in
            r = Result { try Data(contentsOf: lido) }
        }
        if let e1 { throw e1 }
        guard let r else { throw ErroApp("Não consegui ler \(u.lastPathComponent).") }
        return try r.get()
    }
}

/// Exportação ou importação em andamento (continua se você sair dos Ajustes).
@MainActor @Observable
final class CopiaEmCurso {
    static let shared = CopiaEmCurso()
    private(set) var titulo: String?         // nil = nada rodando
    private(set) var fracao = 0.0
    @ObservationIgnored private var tarefa: Task<Void, Never>?
    var rodando: Bool { titulo != nil }

    /// fim: a mensagem a mostrar (nil = cancelada).
    private func rodar(_ estudio: Estudio, _ t: String, _ corpo: @escaping @MainActor (@escaping @Sendable (Double) -> Void) async throws -> String,
                       fim: @escaping @MainActor (String?) -> Void) {
        guard !rodando else { return }
        titulo = t; fracao = 0
        UIApplication.shared.isIdleTimerDisabled = true
        tarefa = Task { @MainActor in
            var msg: String?
            do {
                msg = try await corpo { p in Task { @MainActor in if self.rodando { self.fracao = p } } }
            } catch is CancellationError {
            } catch {
                msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            self.titulo = nil
            self.tarefa = nil
            estudio.atualizarTela()
            fim(msg)
        }
    }

    func cancelar() { tarefa?.cancel() }

    func exportar(_ estudio: Estudio, para destino: URL, originais: Bool, modelos: Bool, fim: @escaping @MainActor (String?) -> Void) {
        let itens = estudio.historico.itens
        rodar(estudio, "Exportando", { avisar in
            let trabalho = Task.detached(priority: .userInitiated) {
                try CopiaHistorico.exportar(itens, para: destino, originais: originais, modelos: modelos, andamento: avisar)
            }
            let f = try await withTaskCancellationHandler { try await trabalho.value } onCancel: { trabalho.cancel() }
            return "Cópia pronta e conferida: \(f.itens) \(f.itens == 1 ? "resultado" : "resultados"), \(f.arquivos) arquivos, \(ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file)). Está em “\(destino.lastPathComponent) › \(f.pasta)”."
        }, fim: fim)
    }

    func importar(_ estudio: Estudio, _ a: CopiaHistorico.Aberta, escolhida: URL, fim: @escaping @MainActor (String?) -> Void) {
        let jaTem = Set(estudio.historico.itens.map(\.id))
        rodar(estudio, "Importando", { avisar in
            let trabalho = Task.detached(priority: .userInitiated) {
                (try CopiaHistorico.importar(a, escolhida: escolhida, jaTem: jaTem, andamento: avisar),
                 CopiaHistorico.presetsDaCopia(a, escolhida: escolhida))
            }
            let (t, presets) = try await withTaskCancellationHandler { try await trabalho.value } onCancel: { trabalho.cancel() }
            estudio.historico.juntar(t.itens)
            if let d = presets.video { MeusPresets.shared.juntar(d) }
            if let d = presets.imagem { MeusPresetsImagem.shared.juntar(d) }
            Preparacao.shared.recarregar()
            var m = "\(t.itens.count) \(t.itens.count == 1 ? "resultado trazido" : "resultados trazidos")."
            if t.itens.isEmpty && t.deFora == 0 { m = "Nenhum resultado novo: os da cópia já estavam aqui." }
            if t.deFora > 0 {
                m += " \(t.deFora) \(t.deFora == 1 ? "ficou" : "ficaram") de fora: um arquivo não pôde ser lido. Se a cópia está no iCloud, confira a internet e importe de novo; só vem o que falta."
            }
            if t.faltaram > 0 { m += " \(t.faltaram) \(t.faltaram == 1 ? "arquivo não estava" : "arquivos não estavam") na cópia." }
            return m
        }, fim: fim)
    }
}
