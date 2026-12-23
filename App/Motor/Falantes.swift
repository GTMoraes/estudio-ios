import Foundation

// MARK: - quem fala

/// Uma pessoa que fala na transcrição ou na legenda.
struct Falante: Codable, Equatable, Identifiable {
    var id: Int
    var nome: String
    var cor: String?                 // "#RRGGBB"; nil = automática

    static func nomePadrao(_ n: Int) -> String { "Pessoa \(n)" }

    /// O nome para mostrar (o campo pode ter ficado vazio).
    var rotulo: String {
        let n = nome.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? Self.nomePadrao(id) : n
    }

    /// Continua com o nome que o app deu ("Pessoa 2")?
    var semNome: Bool {
        nome.isEmpty || (nome.hasPrefix("Pessoa ") && Int(nome.dropFirst(7)) != nil)
    }
}

/// Trecho do áudio em que uma pessoa fala (o identificador entrega uma pessoa por vez, em ordem).
struct TrechoFalante: Codable, Equatable {
    var inicio: Double
    var fim: Double
    var pessoa: Int
}

/// Quando "Fulano:" aparece na frente da legenda (no vídeo e no .srt).
enum NomeNaLegenda: String, CaseIterable, Identifiable {
    case nunca, troca, sempre
    var id: String { rawValue }
    var rotulo: String {
        switch self {
        case .nunca: return "Não"
        case .troca: return "Só quando troca"
        case .sempre: return "Em toda legenda"
        }
    }
}

/// Até onde vale a troca de quem fala feita num bloco.
enum AlcanceFalante { case bloco, ateATroca }

// MARK: - dos trechos do identificador para as palavras

/// O identificador diz "de 3,2 s a 5,1 s fala a pessoa 2"; a transcrição tem o tempo de cada palavra. Aqui
/// cada palavra ganha uma pessoa. Os dois tempos erram alguns décimos, então a troca cai de preferência no
/// fim de uma frase, numa pausa ou numa vírgula: escolhe-se a sequência de pessoas mais barata para a fala
/// inteira (Viterbi), em que discordar do identificador custa e trocar de pessoa no meio da frase também.
enum AtribuirFalantes {
    struct Palavra {
        var inicio: Double
        var fim: Double
        var fechaFrase: Bool
        var virgula: Bool
    }

    /// Quanto custa, por segundo de palavra, contrariar o identificador.
    static let pesoVoz = 6.0

    /// A pessoa de cada palavra. porFrase: a troca só pode cair entre frases (transcrição sem o tempo de
    /// cada palavra). nil quando não há o que atribuir.
    static func rotulos(_ ps: [Palavra], _ trechos: [TrechoFalante], porFrase: Bool = false) -> [Int]? {
        let ts = trechos.filter { $0.fim > $0.inicio }.sorted { $0.inicio < $1.inicio }
        guard !ps.isEmpty, !ts.isEmpty else { return nil }
        let pessoas = Array(Set(ts.map(\.pessoa))).sorted()
        let n = pessoas.count
        guard n > 1 else { return Array(repeating: pessoas[0], count: ps.count) }
        var posicao: [Int: Int] = [:]
        for (k, p) in pessoas.enumerated() { posicao[p] = k }

        var custo = Array(repeating: 0.0, count: n)
        var veioDe = Array(repeating: Array(repeating: 0, count: n), count: ps.count)
        for i in ps.indices {
            let local = custoDaVoz(ps[i], ts, posicao, n)
            if i == 0 {
                custo = local
                for k in 0..<n { veioDe[0][k] = k }
                continue
            }
            let troca = custoDaTroca(ps[i - 1], ps[i], porFrase: porFrase)
            var melhor = 0
            for k in 1..<n where custo[k] < custo[melhor] { melhor = k }
            var novo = custo
            for k in 0..<n {
                if custo[melhor] + troca < custo[k] {
                    novo[k] = custo[melhor] + troca + local[k]; veioDe[i][k] = melhor
                } else {
                    novo[k] = custo[k] + local[k]; veioDe[i][k] = k
                }
            }
            custo = novo
        }
        var k = 0
        for j in 1..<n where custo[j] < custo[k] { k = j }
        var saida = Array(repeating: pessoas[0], count: ps.count)
        for i in ps.indices.reversed() { saida[i] = pessoas[k]; k = veioDe[i][k] }
        return saida
    }

    /// Quanto custa dar a palavra a cada pessoa: zero para quem fala durante ela inteira.
    private static func custoDaVoz(_ p: Palavra, _ ts: [TrechoFalante], _ posicao: [Int: Int], _ n: Int) -> [Double] {
        let dur = max(0.02, p.fim - p.inicio)
        let peso = min(1.0, max(0.12, dur)) * pesoVoz
        var dentro = Array(repeating: 0.0, count: n)
        var perto = Array(repeating: 0.0, count: n)
        // primeiro trecho que ainda não acabou 1 s antes da palavra (os fins também estão em ordem)
        var a = 0, b = ts.count
        while a < b { let m = (a + b) / 2; if ts[m].fim > p.inicio - 1 { b = m } else { a = m + 1 } }
        var j = a
        while j < ts.count, ts[j].inicio < p.fim + 1 {
            if let k = posicao[ts[j].pessoa] {
                let juntos = min(p.fim, ts[j].fim) - max(p.inicio, ts[j].inicio)
                if juntos > 0 { dentro[k] += juntos }
                else { perto[k] = max(perto[k], 1 + juntos) }          // −juntos = distância até o trecho
            }
            j += 1
        }
        let total = dentro.reduce(0, +)
        // palavra que caiu num silêncio do identificador: vale, com menos peso, quem fala mais perto
        let falta = max(0, 1 - total / dur)
        return (0..<n).map { k -> Double in
            let durante: Double = dentro[k] / dur
            let vizinho: Double = falta * 0.35 * perto[k]
            return peso * (1 - min(1, durante + vizinho))
        }
    }

    private static func custoDaTroca(_ antes: Palavra, _ depois: Palavra, porFrase: Bool) -> Double {
        if antes.fechaFrase { return 0.35 }
        if porFrase { return .infinity }
        let pausa = depois.inicio - antes.fim
        if pausa >= 0.5 { return 0.7 }
        if antes.virgula { return 1.5 }
        return pausa >= 0.2 ? 2.2 : 3.2
    }
}

// MARK: - impressão das vozes

/// A impressão da voz de cada fala: o vetor que o modelo de timbre devolve (ImpressaoVoz.swift). Fica guardada ao lado do
/// projeto para rever o resto pelas suas correções na hora, sem reler o áudio.
struct Vozes: Codable, Equatable {
    struct Fala: Codable, Equatable {
        var i: Double
        var f: Double
        var v: Data                  // um byte por número: só a direção do vetor importa
    }
    var falas: [Fala] = []
    /// Gravação com uma pessoa em cada canal: quem fala a cada instante (CanaisSeparados). A cópia guardada do áudio é
    /// mono, então refazer depende disto.
    var canais: Data?
    /// Com o que foi feito: "novo", "anterior" ou "canais". aviso: o que saiu diferente do combinado (o novo falhou, o Neural
    /// Engine recusou). semConferencia: por que não deu para conferir frase por frase.
    var separador: String?
    var aviso: String?
    var semConferencia: String?

    /// Para o item pronto, quando a identificação saiu pior do que devia.
    var notaDoItem: String? {
        if separador == "anterior", let aviso { return "Quem fala: usei o modelo anterior. \(aviso)" }
        return semConferencia.map { "Quem fala: não deu para conferir frase por frase. (\($0))" }
    }

    static func compactar(_ v: [Float]) -> Data? {
        guard !v.isEmpty, v.allSatisfy({ $0.isFinite }) else { return nil }
        let maior = v.reduce(Float(0)) { max($0, abs($1)) }
        guard maior > 0 else { return nil }
        return Data(v.map { UInt8(bitPattern: Int8(($0 / maior * 127).rounded())) })
    }

    /// De volta a números, com comprimento 1 (o produto de dois vetores é a semelhança, de −1 a 1).
    static func abrir(_ d: Data) -> [Float] { normalizar(d.map { Float(Int8(bitPattern: $0)) }) }

    static func normalizar(_ v: [Float]) -> [Float] {
        let n = v.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        return n > 0 ? v.map { $0 / n } : v
    }

    static func semelhanca(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return -1 }
        var s: Float = 0
        for k in a.indices { s += a[k] * b[k] }
        return s
    }

    static func ler(_ u: URL) -> Vozes? {
        (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(Vozes.self, from: $0) }
    }

    func gravar(_ u: URL) {
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: u, options: .atomic) }
    }
}

/// Uma fala com a voz dela, as palavras que ela cobre e quem está marcado.
private struct FalaComVoz {
    var v: [Float]
    var peso: Float                  // segundos
    var palavras: [Int]
    var pessoa: Int?                 // a mais presente nas palavras dela
    var fixa: Bool                   // você escolheu à mão quem fala aqui
    var mista: Bool                  // você marcou duas pessoas dentro dela: não serve de referência
}

// MARK: - no projeto (legenda e transcrição)

extension ProjetoLegenda {
    /// Há identificação (mesmo que só tenha achado uma pessoa).
    var temFalantes: Bool { !(falantes ?? []).isEmpty }
    /// Mais de uma pessoa: só aí o nome e as cores aparecem.
    var variosFalantes: Bool { (falantes ?? []).count > 1 }

    func falante(_ id: Int?) -> Falante? {
        guard let id else { return nil }
        return falantes?.first { $0.id == id }
    }

    /// Quem fala no bloco (a pessoa com mais tempo de fala nele).
    func falanteDo(_ b: BlocoLegenda) -> Falante? { falante(maisPresente(Array(b.indices))) }

    /// Alguma palavra do bloco ficou com dúvida entre duas vozes?
    func emDuvida(_ b: BlocoLegenda) -> Bool { palavras[b.indices].contains { $0.duvida == true } }

    private func maisPresente(_ indices: [Int]) -> Int? {
        var tempos: [Int: Double] = [:]
        for i in indices { if let p = palavras[i].falante { tempos[p, default: 0] += max(0.02, palavras[i].fim - palavras[i].inicio) } }
        return tempos.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// Segundos de fala de cada pessoa.
    var tempoDeFala: [Int: Double] {
        var t: [Int: Double] = [:]
        for p in palavras { if let f = p.falante { t[f, default: 0] += max(0, p.fim - p.inicio) } }
        return t
    }

    // MARK: identificação

    /// Um bloco nunca mistura duas pessoas: fecha o bloco em cada troca, sem mexer nos outros cortes.
    mutating func separarPorFalante() {
        guard temFalantes, palavras.count > 1 else { return }
        for i in 0..<(palavras.count - 1) where palavras[i].falante != palavras[i + 1].falante {
            palavras[i].fimDeBloco = true
            palavras[i].quebraDepois = false
        }
    }

    /// Traz quem fala de uma identificação feita sobre uma cópia deste projeto. Pelo tempo de cada palavra: o texto
    /// pode ter sido corrigido enquanto as vozes eram separadas.
    mutating func receberFalantes(de novo: ProjetoLegenda) {
        falantes = novo.falantes
        guard !novo.palavras.isEmpty else { return }
        func meio(_ p: PalavraLegenda) -> Double { (p.inicio + p.fim) / 2 }
        var k = 0
        for i in palavras.indices {
            let m = meio(palavras[i])
            while k + 1 < novo.palavras.count, abs(meio(novo.palavras[k + 1]) - m) <= abs(meio(novo.palavras[k]) - m) { k += 1 }
            palavras[i].falante = novo.palavras[k].falante
            palavras[i].falanteFixo = novo.palavras[k].falanteFixo
            palavras[i].duvida = novo.palavras[k].duvida
        }
        separarPorFalante()
    }

    /// Depois de identificar de novo: cada pessoa fica com o nome (e a cor) de quem falava nos mesmos lugares.
    mutating func herdarNomes(de antigo: ProjetoLegenda) {
        guard antigo.palavras.count == palavras.count, let velhos = antigo.falantes, var novos = falantes else { return }
        var juntos: [[Int]: Double] = [:]
        for i in palavras.indices {
            if let n = palavras[i].falante, let v = antigo.palavras[i].falante {
                juntos[[n, v], default: 0] += max(0.02, palavras[i].fim - palavras[i].inicio)
            }
        }
        var usadosN = Set<Int>(), usadosV = Set<Int>()
        for (par, _) in juntos.sorted(by: { ($0.value, $1.key[0]) > ($1.value, $0.key[0]) }) {
            guard !usadosN.contains(par[0]), !usadosV.contains(par[1]) else { continue }
            usadosN.insert(par[0]); usadosV.insert(par[1])
            guard let v = velhos.first(where: { $0.id == par[1] }), let k = novos.firstIndex(where: { $0.id == par[0] }) else { continue }
            if !v.semNome { novos[k].nome = v.nome }
            novos[k].cor = v.cor
        }
        falantes = novos
    }

    // MARK: correções

    /// Troca quem fala: só neste bloco, ou daqui até a próxima troca de pessoa. O que você escolhe à mão
    /// fica marcado e serve de referência para rever o resto.
    mutating func trocarFalante(_ b: BlocoLegenda, para id: Int, alcance: AlcanceFalante = .bloco) {
        guard falante(id) != nil else { return }
        var ultima = b.indices.upperBound - 1
        if alcance == .ateATroca {
            let atual = maisPresente(Array(b.indices))
            while ultima + 1 < palavras.count, palavras[ultima + 1].falante == atual { ultima += 1 }
        }
        for i in b.indices.lowerBound...ultima {
            palavras[i].falante = id
            palavras[i].falanteFixo = true
            palavras[i].duvida = nil
        }
        separarPorFalante()
    }

    /// Pessoa nova, ainda sem falas. Devolve o identificador dela.
    @discardableResult
    mutating func novoFalante(_ nome: String = "") -> Int {
        var lista = falantes ?? []
        let id = (lista.map(\.id).max() ?? 0) + 1
        var n = 1
        while lista.contains(where: { $0.nome == Falante.nomePadrao(n) }) { n += 1 }
        lista.append(Falante(id: id, nome: nome.isEmpty ? Falante.nomePadrao(n) : nome))
        falantes = lista
        return id
    }

    /// "É a mesma pessoa que…": as falas de `a` passam para `b`, e `a` sai da lista.
    mutating func juntarFalantes(_ a: Int, com b: Int) {
        guard a != b, var lista = falantes, let ka = lista.firstIndex(where: { $0.id == a }),
              let kb = lista.firstIndex(where: { $0.id == b }) else { return }
        for i in palavras.indices where palavras[i].falante == a { palavras[i].falante = b }
        // quem já tinha nome de verdade empresta o dele
        if lista[kb].semNome && !lista[ka].semNome { lista[kb].nome = lista[ka].nome }
        lista.remove(at: ka)
        falantes = lista
        for i in palavras.indices { palavras[i].duvida = nil }
    }

    /// Tira da lista uma pessoa que ficou sem nenhuma fala.
    mutating func apagarFalanteVazio(_ id: Int) {
        guard !palavras.contains(where: { $0.falante == id }) else { return }
        falantes?.removeAll { $0.id == id }
    }

    /// Marcar à mão, sem o identificador: começa com tudo na primeira de duas pessoas.
    mutating func marcarAMao() {
        falantes = [Falante(id: 1, nome: Falante.nomePadrao(1)), Falante(id: 2, nome: Falante.nomePadrao(2))]
        for i in palavras.indices { palavras[i].falante = 1; palavras[i].falanteFixo = nil; palavras[i].duvida = nil }
    }

    /// Volta a ser uma legenda sem narradores (os blocos ficam como estão).
    mutating func tirarFalantes() {
        falantes = nil; corPorFalante = nil; nomeNaLegenda = nil; nomeNoTexto = nil
        for i in palavras.indices { palavras[i].falante = nil; palavras[i].falanteFixo = nil; palavras[i].duvida = nil }
    }

    var temCorrecoes: Bool { palavras.contains { $0.falanteFixo == true } }

    // MARK: vozes

    /// Junta cada voz guardada com as palavras dela. Pelo tempo, porque o texto pode ter sido corrigido depois.
    private func comVozes(_ v: Vozes) -> [FalaComVoz] {
        let falas = v.falas.sorted { $0.i < $1.i }
        var palavrasDe = Array(repeating: [Int](), count: falas.count)
        var k = 0
        for i in palavras.indices.sorted(by: { palavras[$0].inicio < palavras[$1].inicio }) {
            let meio = (palavras[i].inicio + palavras[i].fim) / 2
            while k < falas.count, falas[k].f < meio { k += 1 }
            if k < falas.count, falas[k].i <= meio { palavrasDe[k].append(i) }
        }
        return falas.indices.compactMap { k in
            let ws = palavrasDe[k]
            guard !ws.isEmpty else { return nil }
            func dur(_ i: Int) -> Double { max(0.02, palavras[i].fim - palavras[i].inicio) }
            let fixas = ws.filter { palavras[$0].falanteFixo == true }
            let mista = Set(fixas.compactMap { palavras[$0].falante }).count > 1
            let fixa = !fixas.isEmpty && fixas.reduce(0) { $0 + dur($1) } * 2 >= ws.reduce(0) { $0 + dur($1) }
            return FalaComVoz(v: Vozes.abrir(falas[k].v), peso: Float(max(0.1, falas[k].f - falas[k].i)), palavras: ws,
                              pessoa: maisPresente(fixa ? fixas : ws), fixa: fixa, mista: mista)
        }
    }

    private static func somar(_ soma: inout [Int: [Float]], _ p: Int, _ v: [Float], _ peso: Float) {
        var s = soma[p] ?? Array(repeating: 0, count: v.count)
        guard s.count == v.count else { return }
        for k in v.indices { s[k] += v[k] * peso }
        soma[p] = s
    }

    /// "Rever o resto pelas minhas correções": as falas que você corrigiu viram a referência de cada pessoa e as outras
    /// são conferidas de novo pelo timbre. O que você marcou à mão não muda. Devolve quantas falas mudaram.
    @discardableResult
    mutating func reverPelasCorrecoes(_ v: Vozes) -> Int {
        guard let ids = falantes?.map(\.id), ids.count > 1 else { return 0 }
        let falas = comVozes(v).filter { f in !f.mista && f.pessoa.map(ids.contains) == true }
        guard falas.contains(where: \.fixa) else { return 0 }
        let temMarcas = palavras.contains { $0.abreTrecho != nil }
        let pecas = falas.map { f -> PecaFala in
            let a = f.palavras.min() ?? 0, b = f.palavras.max() ?? 0
            let troca = a == 0 ? 0 : Conferencia.custoDaTroca(fechaFrase: terminaFrase(a - 1, temMarcas: temMarcas),
                                                              virgula: palavras[a - 1].texto.hasSuffix(","),
                                                              pausa: palavras[a].inicio - palavras[a - 1].fim)
            return PecaFala(palavras: a..<(b + 1), inicio: palavras[a].inicio, fim: palavras[b].fim, troca: troca)
        }
        let atual = falas.map { f in ids.firstIndex { $0 == f.pessoa } ?? 0 }
        // quem está com a fala agora conta um pouco; o que decide é o timbre
        let r = Conferencia.decidir(pecas, ouvido: atual.map { q in ids.indices.map { $0 == q ? 0.6 : 0 } }, vozes: falas.map(\.v),
                                    pessoas: ids.count, fixas: falas.indices.map { falas[$0].fixa ? atual[$0] : nil })
        var trocadas = 0
        for k in falas.indices where !falas[k].fixa {
            if r.pessoa[k] != atual[k] { trocadas += 1 }
            for i in falas[k].palavras where palavras[i].falanteFixo != true {
                palavras[i].falante = ids[r.pessoa[k]]
                palavras[i].duvida = r.folga[k] < Conferencia.duvida ? true : nil
            }
        }
        separarPorFalante()
        return trocadas
    }

    /// Trechos para ouvir a voz de uma pessoa, do mais característico para o menos (até 6).
    func amostras(_ id: Int, _ v: Vozes?) -> [(inicio: Double, fim: Double)] {
        if let v {
            let falas = comVozes(v).filter { !$0.mista && $0.pessoa != nil }
            var soma: [Int: [Float]] = [:]
            for f in falas { Self.somar(&soma, f.pessoa!, f.v, f.peso) }
            let vozes = soma.mapValues { Vozes.normalizar($0) }
            let notas = falas.filter { $0.pessoa == id && $0.peso >= 1 }.compactMap { f -> (Float, Double, Double)? in
                guard let minha = vozes[id], let a = f.palavras.min(), let b = f.palavras.max() else { return nil }
                let outra = vozes.filter { $0.key != id }.map { Vozes.semelhanca(f.v, $0.value) }.max() ?? 0
                let nota = Vozes.semelhanca(f.v, minha) - outra + min(f.peso, 5) * 0.03
                return (nota, palavras[a].inicio, palavras[b].fim)
            }
            if !notas.isEmpty { return notas.sorted { $0.0 > $1.0 }.prefix(6).map { ($0.1, $0.2) } }
        }
        // sem as vozes (marcado à mão): os blocos mais longos dela
        return blocos.filter { falanteDo($0)?.id == id }
            .sorted { $0.fim - $0.inicio > $1.fim - $1.inicio }.prefix(6).map { ($0.inicio, $0.fim) }
    }

    // MARK: cores e nomes

    static let paletaFalantes = ["#FFFFFF", "#64D2FF", "#FFD60A", "#30D158", "#FF9F0A", "#FF6482", "#BF5AF2", "#D4B483", "#9BE564"]

    /// A cor da pessoa. Automática: a primeira fica com a cor do estilo; as outras, com as da paleta que não
    /// se confundem com ela.
    func cor(_ f: Falante) -> String {
        if let c = f.cor { return c }
        guard let k = falantes?.firstIndex(where: { $0.id == f.id }), k > 0 else { return estilo.cor }
        let livres = Self.paletaFalantes.filter { Self.diferenca($0, estilo.cor) > 90 }
        return livres[(k - 1) % livres.count]
    }

    private static func diferenca(_ a: String, _ b: String) -> Double {
        func partes(_ s: String) -> [Double] {
            let n = Int(s.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), radix: 16) ?? 0
            return [Double((n >> 16) & 255), Double((n >> 8) & 255), Double(n & 255)]
        }
        let (p, q) = (partes(a), partes(b))
        return zip(p, q).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }.squareRoot()
    }

    var modoNome: NomeNaLegenda {
        get { nomeNaLegenda.flatMap(NomeNaLegenda.init(rawValue:)) ?? .nunca }
        set { nomeNaLegenda = newValue == .nunca ? nil : newValue.rawValue }
    }

    /// O nome que vai na frente do bloco `k` (nil = nenhum).
    func nomeNoBloco(_ k: Int, _ bs: [BlocoLegenda]) -> String? {
        guard variosFalantes, modoNome != .nunca, let f = falanteDo(bs[k]) else { return nil }
        if modoNome == .troca, k > 0, falanteDo(bs[k - 1])?.id == f.id { return nil }
        return f.rotulo
    }

    /// Como um bloco vai para a tela: as palavras, com "Fulano:" na frente se for o caso, e a cor de cada uma.
    struct BlocoNaTela {
        var palavras: [PalavraLegenda]
        var cores: [String]?         // nil = a cor do estilo em tudo
        var desloca: Int             // 1 quando o nome ocupa a primeira posição (o índice da palavra falada anda um)
        var linhas: Int
    }

    func naTela(_ k: Int, _ bs: [BlocoLegenda]) -> BlocoNaTela {
        var r = BlocoNaTela(palavras: Array(palavras[bs[k].indices]), cores: nil, desloca: 0, linhas: linhas)
        guard variosFalantes, let f = falanteDo(bs[k]), var nome = r.palavras.first else { return r }
        if let n = nomeNoBloco(k, bs) {
            nome.texto = n + ":"; nome.quebraDepois = false; nome.fimDeBloco = false
            r.palavras.insert(nome, at: 0)
            r.desloca = 1
            r.linhas += 1                // o nome pode precisar de uma linha a mais; se couber junto, fica junto
        }
        if corPorFalante == true { r.cores = Array(repeating: cor(f), count: r.palavras.count) }
        return r
    }

    // MARK: textos

    /// Texto corrido com quem fala: "Fulano:" no começo de cada fala e uma linha em branco na troca. As
    /// quebras de linha são as da transcrição.
    var textoComFalantes: String {
        var linhas: [String] = []
        var atual = ""
        var quem: Int?
        for (i, p) in palavras.enumerated() {
            let troca = i == 0 || p.falante != quem
            if troca || p.abreTrecho == true {
                if !atual.isEmpty { linhas.append(atual) }
                atual = ""
            }
            if troca {
                if i > 0 { linhas.append("") }
                if let f = falante(p.falante) { atual = f.rotulo + ":" }
                quem = p.falante
            }
            atual += (atual.isEmpty ? "" : " ") + p.texto
        }
        if !atual.isEmpty { linhas.append(atual) }
        return linhas.joined(separator: "\n")
    }

    /// O .txt e o .srt de uma transcrição com quem fala. O .srt segue as mesmas regras do normal (até 90
    /// letras e 7 s por legenda), sem misturar duas pessoas numa legenda.
    var arquivosDaTranscricao: (texto: String, srt: String) {
        typealias Item = (inicio: Double, fim: Double, texto: String, quem: Int?)
        var itens: [Item] = []
        var a = 0
        for i in palavras.indices where i == palavras.count - 1 || palavras[i].falante != palavras[i + 1].falante {
            let ps = palavras[a...i].map { Segmento.Palavra(inicio: $0.inicio, fim: $0.fim, texto: " " + $0.texto) }
            itens += Legenda.blocosDePalavras(ps).map { ($0.inicio, $0.fim, $0.texto, palavras[a].falante) }
            a = i + 1
        }
        let srt = itens.enumerated().map { k, b -> String in
            var nome = ""
            if variosFalantes, modoNome != .nunca, let f = falante(b.quem),
               modoNome == .sempre || k == 0 || itens[k - 1].quem != b.quem { nome = f.rotulo + ": " }
            return "\(k + 1)\n\(Legenda.tempo(b.inicio)) --> \(Legenda.tempo(b.fim))\n\(nome)\(b.texto)\n"
        }.joined(separator: "\n")
        return (variosFalantes && nomeNoTexto != false ? textoComFalantes : textoDasFrases, srt)
    }

    /// O texto como a transcrição normal grava: um trecho por linha.
    private var textoDasFrases: String {
        var linhas: [String] = []
        for p in palavras {
            if p.abreTrecho == true || linhas.isEmpty { linhas.append(p.texto) }
            else { linhas[linhas.count - 1] += " " + p.texto }
        }
        return linhas.joined(separator: "\n")
    }
}
