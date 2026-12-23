import CoreML
import Foundation

// Roda o separador de vozes do app (Nemotron.swift, ImpressaoVoz.swift e Conferencia.swift, sem mudar uma linha) num Mac, em
// conversas com o gabarito de quem fala, e escreve o resultado na página da execução. Uso: teste <modelos> <timbre.mlmodelc> <conversa>...
// Cada conversa é um .wav de 16 kHz mono e um .json ao lado: [{"i": começo, "f": fim, "q": quem}], uma entrada por fala.

struct ErroApp: LocalizedError { let mensagem: String; init(_ m: String) { mensagem = m }; var errorDescription: String? { mensagem } }
enum Fontes { static func importadas() -> [String] { [] } }
enum EstilosSalvos { static func ler() -> [PresetLegenda] { [] } }

struct Fala: Decodable { var i: Double; var f: Double; var q: String }

func lerWav(_ u: URL) throws -> [Float] {
    let d = [UInt8](try Data(contentsOf: u))
    var k = 12
    while k + 8 <= d.count {
        let n = Int(d[k + 4]) | Int(d[k + 5]) << 8 | Int(d[k + 6]) << 16 | Int(d[k + 7]) << 24
        if d[k..<(k + 4)].elementsEqual("data".utf8) {
            return stride(from: k + 8, to: min(d.count, k + 8 + n) - 1, by: 2).map { Float(Int16(bitPattern: UInt16(d[$0]) | UInt16(d[$0 + 1]) << 8)) / 32768 }
        }
        k += 8 + n + n % 2
    }
    throw ErroApp("\(u.lastPathComponent) não é um .wav que eu saiba ler")
}

/// O resultado aparece na página da execução, sem precisar abrir o log.
func anotar(_ titulo: String, _ texto: String, erro: Bool = false) {
    let t = texto.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "\n", with: "%0A")
    print("::\(erro ? "error" : "notice") title=\(titulo)::\(t)")
}

/// Quantas falas ficaram com a pessoa errada (e quais), dada a melhor correspondência entre os números do app e o gabarito.
func placar(_ p: ProjetoLegenda, _ falas: [Fala], _ dono: [Int]) -> (texto: String, quais: [String]) {
    var juntos: [String: Double] = [:]
    for (i, w) in p.palavras.enumerated() { juntos["\(w.falante ?? 0)|\(falas[dono[i]].q)", default: 0] += w.fim - w.inicio }
    var nome: [Int: String] = [:]
    for (par, _) in juntos.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }) {
        let s = par.split(separator: "|"), k = Int(s[0]) ?? 0, q = String(s[1])
        if nome[k] == nil && !nome.values.contains(q) { nome[k] = q }
    }
    var quais: [String] = [], curtas = 0, curtasErradas = 0
    for (n, f) in falas.enumerated() {
        let ws = p.palavras.indices.filter { dono[$0] == n }
        let ficou = ws.map { nome[p.palavras[$0].falante ?? 0] ?? "outra pessoa" }
        let errada = ficou.filter { $0 != f.q }.count * 2 > ws.count
        if errada { quais.append(String(format: "%.1f s (%.1f s) ", f.i, f.f - f.i) + f.q + " > " + (ficou.first { $0 != f.q } ?? "?")) }
        if f.f - f.i <= 1 { curtas += 1; if errada { curtasErradas += 1 } }
    }
    return ("\(quais.count) de \(falas.count) falas com a pessoa errada (\(curtasErradas) de \(curtas) entre as de até 1 s)", quais)
}

func rodar() throws {
    let a = CommandLine.arguments
    guard a.count >= 4 else { throw ErroApp("faltam argumentos") }
    let modelos = URL(fileURLWithPath: a[1]), timbre = URL(fileURLWithPath: a[2])
    var t = Date()
    func tempo() -> String { defer { t = Date() }; return String(format: "%.1f s", Date().timeIntervalSince(t)) }
    // como no app: Neural Engine e, se ele recusar, o processador (no Mac do GitHub, uma máquina virtual, costuma ser ele)
    func abrir<M>(_ nome: String, _ f: (MLComputeUnits) throws -> M) throws -> M {
        do { return try f(.cpuAndNeuralEngine) } catch {
            anotar("Vozes: \(nome)", "não abriu com o Neural Engine, foi só com o processador. \(error)", erro: true)
            return try f(.cpuOnly)
        }
    }
    let ouvinte = try abrir("modelo novo") {
        try Nemotron(modelo: modelos.appendingPathComponent("split/Nemotron3Diarizer_c128_split_w8a8.mlmodelc"), tabelas: modelos, onde: $0)
    }
    let impressao = try abrir("timbre") { try ImpressaoVoz(onde: $0, modelo: timbre) }
    print("modelos abertos em \(tempo())")
    for c in a[3...] {
        let u = URL(fileURLWithPath: c), nome = u.deletingPathExtension().lastPathComponent
        let x = try lerWav(u)
        let falas = try JSONDecoder().decode([Fala].self, from: Data(contentsOf: u.deletingPathExtension().appendingPathExtension("json")))
        // cada fala vira palavras de uns 0,3 s, com ponto no fim
        var p = ProjetoLegenda(), dono: [Int] = []
        for (n, f) in falas.enumerated() {
            let k = max(1, Int(((f.f - f.i) / 0.32).rounded()))
            for z in 0..<k {
                let d = (f.f - f.i) / Double(k)
                p.palavras.append(PalavraLegenda(texto: (z == 0 ? "Palavra" : "palavra") + (z == k - 1 ? "." : ""), inicio: f.i + d * Double(z), fim: f.i + d * Double(z + 1)))
                dono.append(n)
            }
        }
        t = Date()
        let notas = try ouvinte.ouvir(x)
        let tOuvir = tempo()
        let bruta = AtividadeVozes(pessoas: Nemotron.pessoas, passo: Nemotron.passo, valores: notas)
        let atividade = bruta.soAsPrincipais(0)
        let pecas = p.pecasDeFala(atividade)
        let vs = try impressao.timbres(x, pecas.map { ($0.inicio, $0.fim) })
        let tTimbre = tempo()
        let so = p.comFalantes(atividade, pecas, [[Float]?](repeating: nil, count: pecas.count), pedidas: 0)
        let tudo = p.comFalantes(atividade, pecas, vs, pedidas: 0)
        let pessoas = Set(falas.map(\.q)).count, achou = tudo.falantes?.count ?? 0
        let ouvidas = p.palavras.filter { w in atividade.parte(w.inicio, w.fim).reduce(0, +) > 0.3 }.count
        let (antes, depois) = (placar(so, falas, dono), placar(tudo, falas, dono))
        let minutos = String(format: "%.0f s de conversa, %d pessoas", Double(x.count) / 16000, pessoas)
        anotar("Vozes: \(nome)", """
        \(minutos). O modelo ouviu \(atividade.pessoas); o app ficou com \(achou). Ouviu voz em \(ouvidas) de \(p.palavras.count) palavras.
        Só o modelo novo: \(antes.texto).
        Com a conferência: \(depois.texto).
        Erradas no fim: \(depois.quais.prefix(12).joined(separator: "; ")).
        Segundos por pessoa no modelo: \(bruta.tempos.map { String(format: "%.1f", $0) }.joined(separator: " ")).
        Ouvir: \(tOuvir). Timbre de \(pecas.count) peças: \(tTimbre).
        """, erro: achou != pessoas)
        // fala por fala, para conferir a olho no log
        for (n, f) in falas.enumerated() {
            let ws = p.palavras.indices.filter { dono[$0] == n }
            let ouvi = atividade.parte(f.i, f.f).map { String(format: "%.2f", $0) }.joined(separator: "/")
            print(String(format: "%6.2f a %6.2f", f.i, f.f), f.q, "ouvido", ouvi, "ficou com", ws.map { "\(tudo.palavras[$0].falante ?? 0)" }.joined())
        }
    }
}

setvbuf(stdout, nil, _IOLBF, 0)              // linha a linha: se cair no meio, o que já saiu não se perde
do { try rodar() } catch {
    anotar("Vozes: falhou", error.localizedDescription + " | \(error)", erro: true)
    exit(1)
}
