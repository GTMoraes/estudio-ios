import Foundation

// Quem disse cada frase. O separador de vozes ouve a conversa em blocos de vários segundos: a resposta curta ("Sim, é.")
// costuma ir junto com a fala da outra pessoa. Aqui cada frase é conferida sozinha: o timbre dela, sem o áudio dos
// vizinhos, é comparado com o de cada pessoa. Os pesos foram medidos numa ligação real de 32 minutos corrigida à mão e em
// conversas montadas (homem e mulher, mesmo sexo, som de telefone).

// MARK: - o que o separador ouviu

/// Quanto cada pessoa fala em cada instante, de 0 a 1.
struct AtividadeVozes {
    var pessoas: Int
    var passo: Double                // segundos por quadro
    var valores: [Float]             // quadro a quadro: uma nota por pessoa
    /// Quanto vale o que ele diz: 1 = um modelo que ouviu; mais que isso = certeza (cada pessoa num canal).
    var confianca: Float = 1

    var quadros: Int { pessoas > 0 ? valores.count / pessoas : 0 }

    init(pessoas: Int, passo: Double, valores: [Float], confianca: Float = 1) {
        self.pessoas = pessoas; self.passo = passo; self.valores = valores; self.confianca = confianca
    }

    /// De "tanto a tanto, fala a pessoa N".
    init(trechos: [TrechoFalante], passo: Double = 0.01) {
        let ids = Array(Set(trechos.map(\.pessoa))).sorted()
        let n = Int(((trechos.map(\.fim).max() ?? 0) / passo).rounded(.up))
        var v = [Float](repeating: 0, count: max(0, n) * ids.count)
        for t in trechos {
            guard let k = ids.firstIndex(of: t.pessoa) else { continue }
            let a = max(0, Int((t.inicio / passo).rounded())), b = min(n, Int((t.fim / passo).rounded()))
            for q in a..<max(a, b) { v[q * ids.count + k] = 1 }
        }
        self.init(pessoas: ids.count, passo: passo, valores: v)
    }

    /// A parte do tempo entre `a` e `b` em que cada pessoa fala. Duas ao mesmo tempo dividem; silêncio não conta.
    func parte(_ a: Double, _ b: Double) -> [Float] {
        var soma = [Float](repeating: 0, count: pessoas)
        let i = max(0, Int(a / passo)), f = min(quadros, max(i + 1, Int(b / passo)))
        guard i < f else { return soma }
        for q in i..<f {
            var total: Float = 0
            for k in 0..<pessoas { total += valores[q * pessoas + k] }
            let div = max(1, total)
            for k in 0..<pessoas { soma[k] += valores[q * pessoas + k] / div }
        }
        return soma.map { $0 / Float(f - i) }
    }

    /// Segundos de fala de cada pessoa.
    var tempos: [Double] {
        var t = [Double](repeating: 0, count: pessoas)
        for q in 0..<quadros { for k in 0..<pessoas where valores[q * pessoas + k] > 0.5 { t[k] += passo } }
        return t
    }

    /// Fica com as pessoas que falam de verdade: as `n` que mais falam ou, sem um número dado, as que passam de um mínimo
    /// (o modelo às vezes abre uma pessoa a mais por causa de um ruído).
    func soAsPrincipais(_ n: Int) -> AtividadeVozes {
        let t = tempos
        let total = t.reduce(0, +)
        var ficam = t.indices.sorted { t[$0] > t[$1] }
        ficam = n > 0 ? Array(ficam.prefix(n)) : ficam.filter { t[$0] >= max(1, total * 0.004) }
        ficam = ficam.filter { t[$0] > 0 }.sorted()
        guard ficam.count < pessoas else { return self }
        var v = [Float](repeating: 0, count: quadros * ficam.count)
        for q in 0..<quadros { for (z, k) in ficam.enumerated() { v[q * ficam.count + z] = valores[q * pessoas + k] } }
        return AtividadeVozes(pessoas: ficam.count, passo: passo, valores: v, confianca: confianca)
    }

    /// Uma pessoa por vez, em ordem (para achar onde a fala muda de dono).
    var trechos: [TrechoFalante] {
        var saida: [TrechoFalante] = []
        var quem = -1, desde = 0
        for q in 0...quadros {
            var agora = -1
            if q < quadros {
                var maior: Float = 0.5
                for k in 0..<pessoas where valores[q * pessoas + k] > maior { maior = valores[q * pessoas + k]; agora = k }
            }
            if agora != quem {
                if quem >= 0 { saida.append(TrechoFalante(inicio: Double(desde) * passo, fim: Double(q) * passo, pessoa: quem)) }
                quem = agora; desde = q
            }
        }
        return saida
    }
}

/// Gravação com uma pessoa em cada canal (comum em sistema de telefonia): quem fala sai da força de cada lado.
enum CanaisSeparados {
    static let passo = 0.05

    /// De cada lado, a força quadro a quadro (em decibéis). Devolve, por quadro, 0 silêncio, 1 esquerdo, 2 direito ou 3 os
    /// dois; nil quando os canais têm a mesma coisa (estéreo comum).
    static func separar(_ e: [Float], _ d: [Float]) -> Data? {
        let n = min(e.count, d.count)
        guard n > 40 else { return nil }
        func faixa(_ v: [Float]) -> (fundo: Float, fala: Float) {
            let o = v.prefix(n).sorted()
            return (o[n / 10], o[min(n - 1, n * 95 / 100)])
        }
        let (fe, fd) = (faixa(e), faixa(d))
        guard fe.fala > -65, fd.fala > -65 else { return nil }          // um dos lados está mudo
        let corteE = max(fe.fundo + 10, fe.fala - 30), corteD = max(fd.fundo + 10, fd.fala - 30)
        var lado = [UInt8](repeating: 0, count: n)
        var so = [0, 0], ativos = 0
        for q in 0..<n {
            let ae = e[q] > corteE, ad = d[q] > corteD
            guard ae || ad else { continue }
            ativos += 1
            // o outro lado costuma ter um eco fraco: vale o que está bem mais forte, cada um na sua escala
            let dif = (e[q] - fe.fala) - (d[q] - fd.fala)
            if ae && ad && abs(dif) <= 8 { lado[q] = 3 }
            else if dif > 0 { lado[q] = 1; so[0] += 1 } else { lado[q] = 2; so[1] += 1 }
        }
        let minimo = max(Int(2 / passo), ativos * 3 / 100)
        guard ativos > 0, so[0] >= minimo, so[1] >= minimo, (so[0] + so[1]) * 100 >= ativos * 80 else { return nil }
        return Data(lado)
    }

    static func atividade(_ lado: Data) -> AtividadeVozes {
        var v: [Float] = []
        v.reserveCapacity(lado.count * 2)
        for b in lado { v.append(b & 1 != 0 ? 1 : 0); v.append(b & 2 != 0 ? 1 : 0) }
        return AtividadeVozes(pessoas: 2, passo: passo, valores: v, confianca: 5)
    }
}

// MARK: - peças

/// Um pedaço de fala que se decide de uma vez: uma frase ou parte dela.
struct PecaFala: Equatable {
    var palavras: Range<Int>
    var inicio: Double
    var fim: Double
    var troca: Float                 // quanto custa a pessoa mudar no começo desta peça
    var traco = false                // o texto abre com "- ": o transcritor percebeu outra pessoa
    var duracao: Double { max(0.02, fim - inicio) }
}

enum Conferencia {
    // Tudo na mesma medida: o quanto cada pista torna uma pessoa mais provável que a outra (logaritmo).
    static let pesoVoz: Float = 14              // por ponto de semelhança do timbre
    static let ouvidoBase: Float = 1.2          // o que o separador ouviu na peça…
    static let ouvidoPorSegundo: Float = 0.9    // …vale mais nas peças longas
    static let ficarNoTraco: Float = 1.2        // continuar a mesma pessoa depois de um "- "
    static let duvida: Float = 1.5              // folga abaixo disso: o editor mostra "?"
    static let mesmaVoz: Float = 0.72           // timbres mais parecidos que isso são da mesma pessoa
    static let menorFala = 0.25                 // mais curta que isso não dá para tirar o timbre

    /// Mudar de pessoa entre duas palavras: fácil depois de um ponto, difícil no meio da frase.
    static func custoDaTroca(fechaFrase: Bool, virgula: Bool, pausa: Double) -> Float {
        if fechaFrase { return 0.35 }
        if pausa >= 0.5 { return 0.7 }
        if virgula { return 1.2 }
        return pausa >= 0.2 ? 1.4 : 2
    }

    struct Resultado {
        var pessoa: [Int]            // de cada peça
        var folga: [Float]           // o quanto a escolhida ganha da segunda
        var vozes: [[Float]]         // o timbre médio de cada pessoa
        var nota: Float              // o quanto as falas combinam com a pessoa em que ficaram
    }

    /// Decide a pessoa de cada peça. ouvido: a parte da peça que o separador deu a cada pessoa. vozes: o timbre (nil quando
    /// curta demais). fixas: as que você escolheu à mão, que valem como referência.
    static func decidir(_ pecas: [PecaFala], ouvido: [[Float]], vozes: [[Float]?], pessoas n: Int,
                        fixas: [Int?]? = nil, confianca: Float = 1) -> Resultado {
        guard !pecas.isEmpty, n > 0 else { return Resultado(pessoa: [], folga: [], vozes: [], nota: 0) }
        let primeira = pecas.indices.map { i -> [Float] in
            let peso = (ouvidoBase + ouvidoPorSegundo * Float(min(pecas[i].duracao, 3))) * confianca
            return ouvido[i].map { $0 * peso }
        }
        func presas(_ e: [[Float]]) -> [[Float]] {
            guard let fixas else { return e }
            return e.indices.map { i in
                guard let f = fixas[i] else { return e[i] }
                return (0..<n).map { $0 == f ? 0 : -50 }
            }
        }
        var quem = caminho(presas(primeira), pecas)
        var evidencia = primeira
        var refs: [[Float]] = []
        for volta in 0..<4 {
            refs = (0..<n).map { k in timbre(de: k, quem, pecas, ouvido, vozes, fixas) }
            evidencia = pecas.indices.map { i -> [Float] in
                guard let v = vozes[i] else { return primeira[i] }
                let s = refs.map { $0.isEmpty ? 0 : max(-1, Vozes.semelhanca(v, $0)) }
                let maior = s.max() ?? 0
                return (0..<n).map { primeira[i][$0] + pesoVoz * (s[$0] - maior) }
            }
            evidencia = presas(evidencia)
            let novo = caminho(evidencia, pecas)
            let parou = novo == quem && volta > 0
            quem = novo
            if parou { break }
        }
        let folga = pecas.indices.map { i -> Float in
            let outra = (0..<n).filter { $0 != quem[i] }.map { evidencia[i][$0] }.max()
            return outra.map { evidencia[i][quem[i]] - $0 } ?? 50
        }
        return Resultado(pessoa: quem, folga: folga, vozes: refs, nota: nota(quem, refs, pecas, vozes))
    }

    /// O timbre médio de uma pessoa: as falas que estão com ela, com mais peso para as longas, para as que o separador
    /// confirma e para as que você marcou. As que destoam saem da conta.
    private static func timbre(de k: Int, _ quem: [Int], _ pecas: [PecaFala], _ ouvido: [[Float]], _ vozes: [[Float]?],
                               _ fixas: [Int?]?) -> [Float] {
        let dela = pecas.indices.filter { quem[$0] == k && vozes[$0] != nil }
        let longas = dela.filter { pecas[$0].duracao >= 0.8 }
        let usa = longas.count >= 2 ? longas : dela
        guard let tamanho = usa.first.flatMap({ vozes[$0]?.count }) else { return [] }
        let peso = usa.map { i -> Float in
            Float(min(pecas[i].duracao, 3)) * (0.3 + ouvido[i][k]) * (fixas?[i] != nil ? 3 : 1)
        }
        func media(_ quais: [Int]) -> [Float] {
            var s = [Float](repeating: 0, count: tamanho)
            for z in quais { if let v = vozes[usa[z]], v.count == tamanho { for d in 0..<tamanho { s[d] += v[d] * peso[z] } } }
            return Vozes.normalizar(s)
        }
        var m = media(Array(usa.indices))
        for _ in 0..<2 {
            let s = usa.map { Vozes.semelhanca(vozes[$0] ?? [], m) }
            let corte = s.sorted()[s.count / 2] - 0.25
            m = media(usa.indices.filter { s[$0] >= corte })
        }
        return m
    }

    private static func nota(_ quem: [Int], _ refs: [[Float]], _ pecas: [PecaFala], _ vozes: [[Float]?]) -> Float {
        var soma: Float = 0, total: Float = 0
        for i in pecas.indices {
            guard let v = vozes[i], refs.count > 1, !refs[quem[i]].isEmpty else { continue }
            let outra = refs.indices.filter { $0 != quem[i] && !refs[$0].isEmpty }.map { Vozes.semelhanca(v, refs[$0]) }.max() ?? 0
            let d = Float(pecas[i].duracao)
            soma += d * (Vozes.semelhanca(v, refs[quem[i]]) - outra); total += d
        }
        return total > 0 ? soma / total : 0
    }

    /// A sequência de pessoas mais provável (Viterbi): mudar custa conforme o lugar.
    private static func caminho(_ e: [[Float]], _ pecas: [PecaFala]) -> [Int] {
        let n = e[0].count
        var ganho = e[0]
        var veio = [[Int]](repeating: Array(0..<n), count: e.count)
        for i in 1..<max(1, e.count) {
            let fica: Float = pecas[i].traco ? ficarNoTraco : 0
            var novo = ganho
            for k in 0..<n {
                var melhor = ganho[k] - fica, de = k
                for j in 0..<n where j != k && ganho[j] - pecas[i].troca > melhor { melhor = ganho[j] - pecas[i].troca; de = j }
                novo[k] = melhor + e[i][k]; veio[i][k] = de
            }
            ganho = novo
        }
        var k = 0
        for j in 1..<max(1, n) where ganho[j] > ganho[k] { k = j }
        var quem = [Int](repeating: 0, count: e.count)
        for i in e.indices.reversed() { quem[i] = k; k = veio[i][k] }
        return quem
    }

    /// Junta as falas só pelo timbre, sem o separador: um segundo ponto de partida para quando ele se perde (duas vozes
    /// parecidas com som de telefone).
    static func agrupar(_ pecas: [PecaFala], _ vozes: [[Float]?], em n: Int) -> [[Float]]? {
        let longas = pecas.indices.filter { pecas[$0].duracao >= 1 && vozes[$0] != nil }
        guard n > 1, longas.count >= 4 * n else { return nil }
        let vs = longas.compactMap { vozes[$0] }
        var acaso: UInt64 = 0x2545F4914F6CDD1D                   // sempre a mesma sequência: o resultado não muda a cada vez
        func sorteio() -> Double { acaso ^= acaso << 13; acaso ^= acaso >> 7; acaso ^= acaso << 17; return Double(acaso % 1_000_003) / 1_000_003 }
        var melhor: (soma: Float, centros: [[Float]])?
        for _ in 0..<8 {
            var centros = [vs[Int(sorteio() * Double(vs.count)) % vs.count]]
            while centros.count < n {                            // os próximos, longe dos que já saíram
                let longe = vs.map { v in max(0, 1 - Double(centros.map { Vozes.semelhanca(v, $0) }.max() ?? 0)) }
                var alvo = sorteio() * longe.reduce(0, +), k = 0
                while k < vs.count - 1, alvo > longe[k] { alvo -= longe[k]; k += 1 }
                centros.append(vs[k])
            }
            var soma: Float = 0
            for _ in 0..<30 {
                var novos = [[Float]](repeating: [Float](repeating: 0, count: vs[0].count), count: n)
                var agora: Float = 0
                for v in vs {
                    let s = centros.map { Vozes.semelhanca(v, $0) }
                    let k = s.indices.max { s[$0] < s[$1] } ?? 0
                    agora += s[k]
                    for d in v.indices { novos[k][d] += v[d] }
                }
                centros = zip(novos, centros).map { novo, velho in novo.contains { $0 != 0 } ? Vozes.normalizar(novo) : velho }
                if abs(agora - soma) < 1e-4 * Float(vs.count) { soma = agora; break }
                soma = agora
            }
            if melhor == nil || soma > melhor!.soma { melhor = (soma, centros) }
        }
        guard let centros = melhor?.centros else { return nil }
        return pecas.indices.map { i in
            guard let v = vozes[i] else { return [Float](repeating: 0, count: n) }
            let s = centros.map { Vozes.semelhanca(v, $0) }
            let k = s.indices.max { s[$0] < s[$1] } ?? 0
            return (0..<n).map { $0 == k ? 1 : 0 }
        }
    }

    /// A identificação inteira, dados o que o separador ouviu e o timbre de cada peça. pedidas: o número de pessoas que você
    /// disse (0 = descobrir).
    static func identificar(_ pecas: [PecaFala], _ atividade: AtividadeVozes, _ vozes: [[Float]?], pedidas: Int,
                            fixas: [Int?]? = nil) -> Resultado {
        var n = max(1, atividade.pessoas)
        var ouvido = pecas.map { atividade.pessoas == 0 ? [0] : atividade.parte($0.inicio, $0.fim) }
        var r = decidir(pecas, ouvido: ouvido, vozes: vozes, pessoas: n, fixas: fixas, confianca: atividade.confianca)
        // com correções suas, elas é que dizem de quem é cada voz: não há por que procurar outro começo
        guard fixas == nil, atividade.confianca == 1 else { return r }
        while true {
            // o mesmo timbre em duas "pessoas" (só procura se você não disse quantas são)
            let mesma = pedidas == 0 && n > 1 ? iguais(r) : nil
            // o segundo começo, só pelo timbre: vale se as falas combinam melhor com as pessoas
            let alvo = max(n, pedidas)
            if alvo > 1, let outro = agrupar(pecas, vozes, em: alvo) {
                let s = decidir(pecas, ouvido: outro, vozes: vozes, pessoas: alvo)
                let antes = Set(r.pessoa).count, agora = Set(s.pessoa).count
                let vale: Bool
                if agora > antes { vale = pedidas > antes && iguais(s) == nil }
                else if agora < antes { vale = false }
                else if mesma == nil { vale = s.nota > r.nota + 0.02 }
                else {
                    // duas iguais: ou o separador contou a mesma pessoa duas vezes (e as junto logo abaixo), ou misturou duas
                    // vozes parecidas, e aí o timbre sozinho separa muito melhor
                    vale = iguais(s) == nil && s.nota >= 0.25 && s.nota > r.nota * 1.5
                }
                if vale { r = s; ouvido = outro; n = alvo }
            }
            guard pedidas == 0, n > 1, let (a, b) = iguais(r) else { return r }
            for i in ouvido.indices { ouvido[i][a] += ouvido[i][b]; ouvido[i].remove(at: b) }
            n -= 1
            r = decidir(pecas, ouvido: ouvido, vozes: vozes, pessoas: n)
        }
    }

    /// Das pessoas em que caiu alguma fala, as duas com o timbre mais parecido, se passar por uma só (a < b).
    private static func iguais(_ r: Resultado) -> (Int, Int)? {
        let usadas = Set(r.pessoa).sorted()
        var par: (Int, Int)?, maior = mesmaVoz
        for a in usadas {
            for b in usadas where a < b && !r.vozes[a].isEmpty && !r.vozes[b].isEmpty {
                let s = Vozes.semelhanca(r.vozes[a], r.vozes[b])
                if s >= maior { par = (a, b); maior = s }
            }
        }
        return par
    }
}

// MARK: - no projeto

extension ProjetoLegenda {
    /// Corta a fala em peças: por frase, nas pausas, onde o separador ouviu outra pessoa e, na frase comprida, a cada 2 s.
    /// porFrase: a transcrição não tem o tempo de cada palavra, então a frase vai inteira.
    func pecasDeFala(_ atividade: AtividadeVozes, porFrase: Bool = false) -> [PecaFala] {
        guard !palavras.isEmpty else { return [] }
        let temMarcas = palavras.contains { $0.abreTrecho != nil }
        func traco(_ i: Int) -> Bool {                       // "- Oi": abre a fala de outra pessoa; "-feira" não
            let t = palavras[i].texto
            guard let c = t.first, "-–—".contains(c) else { return false }
            return t.count == 1 || t.dropFirst().first == " "
        }
        func pausa(_ i: Int) -> Double { palavras[i + 1].inicio - palavras[i].fim }
        /// A fala para depois da palavra `i`?
        func para(_ i: Int) -> Bool {
            if terminaFrase(i, temMarcas: temMarcas) || traco(i + 1) { return true }
            if porFrase { return false }
            return pausa(i) >= 0.35 || palavras[i + 1].inicio < palavras[i].inicio - 0.05      // ou o tempo voltou atrás
        }
        // onde o separador ouviu outra pessoa no meio da frase
        let ouvidas: [Int]? = porFrase ? nil : AtribuirFalantes.rotulos(palavras.indices.map { i in
            AtribuirFalantes.Palavra(inicio: palavras[i].inicio, fim: palavras[i].fim, fechaFrase: terminaFrase(i, temMarcas: temMarcas),
                                     virgula: palavras[i].texto.hasSuffix(","))
        }, atividade.trechos)

        var saida: [PecaFala] = []
        func guardar(_ r: Range<Int>) {
            guard !r.isEmpty else { return }
            let i = r.lowerBound, ini = palavras[i].inicio
            var p = PecaFala(palavras: r, inicio: ini, fim: max(ini + 0.05, palavras[r.upperBound - 1].fim), troca: 0, traco: traco(i))
            if i > 0 {
                p.troca = Conferencia.custoDaTroca(fechaFrase: p.traco || terminaFrase(i - 1, temMarcas: temMarcas),
                                                   virgula: palavras[i - 1].texto.hasSuffix(","), pausa: pausa(i - 1))
            }
            saida.append(p)
        }
        func dura(_ r: Range<Int>) -> Double { palavras[r.upperBound - 1].fim - palavras[r.lowerBound].inicio }
        /// Reparte uma fala comprida em partes de uns 2 s, de preferência numa vírgula ou pausa.
        func repartir(_ r: Range<Int>) {
            let d = dura(r), partes = porFrase ? 1 : Int((d / 2.2).rounded(.up))
            guard partes > 1, r.count > 1 else { guardar(r); return }
            var a = r.lowerBound
            for k in 1..<partes {
                let alvo = palavras[r.lowerBound].inicio + d * Double(k) / Double(partes)
                var melhor: (Int, Double)?
                for i in a..<(r.upperBound - 1) {
                    let longe = abs(palavras[i].fim - alvo)
                    guard longe < 0.8 else { continue }
                    let nota = longe - (palavras[i].texto.hasSuffix(",") ? 0.5 : 0) - min(0.4, max(0, pausa(i)) * 2)
                    if melhor == nil || nota < melhor!.1 { melhor = (i, nota) }
                }
                if let (i, _) = melhor { guardar(a..<(i + 1)); a = i + 1 }
            }
            guardar(a..<r.upperBound)
        }
        var a = 0
        for i in palavras.indices where i == palavras.count - 1 || para(i) {
            // dentro da frase a...i: corta onde a pessoa muda, se sobra fala suficiente dos dois lados
            var b = a
            if let ouvidas {
                for k in a..<i where ouvidas[k] != ouvidas[k + 1] && dura(b..<(k + 1)) >= 0.4 && dura((k + 1)..<(i + 1)) >= 0.4 {
                    repartir(b..<(k + 1)); b = k + 1
                }
            }
            repartir(b..<(i + 1))
            a = i + 1
        }
        return saida
    }

    /// O projeto com a pessoa de cada peça. As pessoas são numeradas pela ordem em que aparecem; refazendo com correções
    /// suas, cada uma continua com o número, o nome e a cor que tinha.
    func comFalantes(_ atividade: AtividadeVozes, _ pecas: [PecaFala], _ vozes: [[Float]?], pedidas: Int) -> ProjetoLegenda {
        var novo = self
        guard !pecas.isEmpty else { return novo }
        // refazendo: de quem é, entre as pessoas que você já nomeou, cada voz que o separador ouviu agora
        var conhecidas: [Int?] = []
        var fixas: [Int?]?
        var ouvida = atividade
        if temCorrecoes, let velhas = falantes, !velhas.isEmpty {
            (ouvida, conhecidas) = casar(atividade, velhas.map(\.id))
            let posicao = Dictionary(uniqueKeysWithValues: conhecidas.enumerated().compactMap { k, id in id.map { ($0, k) } })
            fixas = pecas.map { p in
                // a peça vale como marcada se a maior parte dela foi marcada para a mesma pessoa
                var t: [Int: Double] = [:]
                for i in p.palavras where palavras[i].falanteFixo == true {
                    if let f = palavras[i].falante { t[f, default: 0] += max(0.02, palavras[i].fim - palavras[i].inicio) }
                }
                guard let (f, s) = t.max(by: { $0.value < $1.value }), s * 2 >= p.duracao else { return nil }
                return posicao[f]
            }
        }
        let r = Conferencia.identificar(pecas, ouvida, vozes, pedidas: pedidas, fixas: fixas)
        var numero: [Int: Int] = [:]
        var proximo = (falantes ?? []).map(\.id).max() ?? 0
        if fixas == nil { proximo = 0 }
        for (k, p) in pecas.enumerated() {
            let q = r.pessoa[k]
            let id: Int
            if let ja = numero[q] { id = ja }
            else if conhecidas.indices.contains(q), let c = conhecidas[q] { id = c }
            else { proximo += 1; id = proximo }
            numero[q] = id
            for i in p.palavras {
                if fixas != nil, palavras[i].falanteFixo == true { continue }      // o que você marcou não muda
                novo.palavras[i].falante = id
                novo.palavras[i].falanteFixo = nil
                novo.palavras[i].duvida = r.folga[k] < Conferencia.duvida ? true : nil
            }
        }
        let presentes = Set(novo.palavras.compactMap(\.falante))
        if fixas != nil {
            novo.falantes = (falantes ?? []).filter { presentes.contains($0.id) || !$0.semNome }
                + presentes.filter { id in !(falantes ?? []).contains { $0.id == id } }.sorted().map { Falante(id: $0, nome: Falante.nomePadrao($0)) }
        } else {
            novo.falantes = presentes.sorted().map { Falante(id: $0, nome: Falante.nomePadrao($0)) }
        }
        if presentes.count < 2 { for i in novo.palavras.indices { novo.palavras[i].duvida = nil } }
        novo.separarPorFalante()
        return novo
    }

    /// Casa as vozes de agora com as pessoas que já estavam no projeto, pelo tempo em que falam juntas (o que você marcou
    /// vale mais). Pessoa marcada por você que o separador não ouviu entra como uma voz a mais, para não sumir.
    private func casar(_ a: AtividadeVozes, _ ids: [Int]) -> (AtividadeVozes, [Int?]) {
        var juntos: [[Int]: Double] = [:]
        for p in palavras {
            guard let f = p.falante else { continue }
            let parte = a.parte(p.inicio, p.fim), d = max(0.02, p.fim - p.inicio) * (p.falanteFixo == true ? 5 : 1)
            for k in 0..<a.pessoas where parte[k] > 0 { juntos[[k, f], default: 0] += d * Double(parte[k]) }
        }
        var dono = [Int?](repeating: nil, count: a.pessoas)
        for (par, _) in juntos.sorted(by: { ($0.value, $1.key[0], $1.key[1]) > ($1.value, $0.key[0], $0.key[1]) })
        where dono[par[0]] == nil && !dono.contains(par[1]) && ids.contains(par[1]) { dono[par[0]] = par[1] }
        let faltam = ids.filter { id in !dono.contains(id) && palavras.contains { $0.falante == id && $0.falanteFixo == true } }
        guard !faltam.isEmpty else { return (a, dono) }
        let n = a.pessoas + faltam.count
        var v = [Float](repeating: 0, count: a.quadros * n)
        for q in 0..<a.quadros { for k in 0..<a.pessoas { v[q * n + k] = a.valores[q * a.pessoas + k] } }
        return (AtividadeVozes(pessoas: n, passo: a.passo, valores: v, confianca: a.confianca), dono + faltam.map { $0 })
    }
}
