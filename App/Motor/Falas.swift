import Foundation

/// O que fica guardado de uma transcrição para identificar ou corrigir quem fala depois.
struct FalasGuardadas: Codable, Equatable {
    var nome: String                 // arquivo original
    var base: String                 // nome de saída: <base>.txt e <base>.srt
    var projeto: ProjetoLegenda      // as palavras com o tempo de cada uma e quem fala
    var porFrase: Bool?              // veio da nuvem, sem o tempo de cada palavra: a troca só cai entre frases
}

/// Application Support/Falas/<item>/: <n>.json (as palavras), <n>-vozes.json (a impressão das vozes) e <n>.m4a (uma
/// cópia leve do áudio, para ouvir ao corrigir). <n> é a posição do arquivo no lote; 0 quando é um só.
enum Falas {
    static var raiz: URL {
        var u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Falas", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? u.setResourceValues(v)
        return u
    }

    static func pasta(_ id: UUID) -> URL { raiz.appendingPathComponent(id.uuidString, isDirectory: true) }
    static func audio(_ id: UUID, _ n: Int) -> URL { pasta(id).appendingPathComponent("\(n).m4a") }
    static func vozes(_ id: UUID, _ n: Int) -> URL { pasta(id).appendingPathComponent("\(n)-vozes.json") }
    private static func dados(_ id: UUID, _ n: Int) -> URL { pasta(id).appendingPathComponent("\(n).json") }

    static func temAudio(_ id: UUID, _ n: Int) -> Bool { FileManager.default.fileExists(atPath: audio(id, n).path) }

    static func ler(_ id: UUID, _ n: Int) -> FalasGuardadas? {
        (try? Data(contentsOf: dados(id, n))).flatMap { try? JSONDecoder().decode(FalasGuardadas.self, from: $0) }
    }

    static func gravar(_ id: UUID, _ n: Int, _ f: FalasGuardadas) {
        try? FileManager.default.createDirectory(at: pasta(id), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(f) { try? d.write(to: dados(id, n), options: .atomic) }
    }

    /// Os arquivos do item que têm as palavras guardadas, em ordem.
    static func numeros(_ id: UUID) -> [Int] {
        ((try? FileManager.default.contentsOfDirectory(atPath: pasta(id).path)) ?? [])
            .compactMap { $0.hasSuffix(".json") ? Int($0.dropLast(5)) : nil }.sorted()
    }

    static func apagar(_ id: UUID) { try? FileManager.default.removeItem(at: pasta(id)) }

    // MARK: espaço

    private static var audios: [URL] {
        guard let e = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: [.fileSizeKey]) else { return [] }
        return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "m4a" }
    }

    static func tamanhoDosAudios() -> Int64 {
        audios.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    /// Só os áudios: o texto e quem fala continuam.
    static func apagarAudios() { audios.forEach { try? FileManager.default.removeItem(at: $0) } }
}
