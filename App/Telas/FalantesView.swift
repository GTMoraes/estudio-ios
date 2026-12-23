import SwiftUI
import AVFoundation

// MARK: - antes: a opção em Transcrever, Legendar e no lote

/// "Identificar quem fala": não, descobrir quantas pessoas são ou dizer o número (acerta mais).
struct OpcaoQuemFala: View {
    @Binding var pessoas: Int?           // nil = não; 0 = automático; n = número de pessoas
    var nota: String?

    static let notaDaNuvem = "Da nuvem o texto volta sem o tempo de cada palavra, então a troca de pessoa só cai entre uma frase e outra."

    var body: some View {
        HStack {
            Label("Identificar quem fala", systemImage: "person.2.wave.2")
            Spacer(minLength: 8)
            Picker("Identificar quem fala", selection: $pessoas) {
                Text("Não").tag(nil as Int?)
                Text("Automático").tag(0 as Int?)
                ForEach(2...10, id: \.self) { n in Text("\(n) pessoas").tag(n as Int?) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        if pessoas != nil {
            Text("Separa as vozes no próprio iPhone. Dizer o número de pessoas costuma acertar mais que o automático."
                 + SeparadorVozes.novo.avisoDeDownload)
                .font(.footnote).foregroundStyle(Tema.texto2)
            if let nota { Text(nota).font(.footnote).foregroundStyle(Tema.texto2) }
        }
    }
}

// MARK: - peças dos dois editores

/// Bolinha com a cor e o nome de quem fala; "?" quando a voz ficou parecida com a de outra pessoa.
struct EtiquetaFalante: View {
    let projeto: ProjetoLegenda
    let bloco: BlocoLegenda

    var body: some View {
        if projeto.variosFalantes, let f = projeto.falanteDo(bloco) {
            HStack(spacing: 5) {
                Circle().fill(Color(uiColor: UIColor(hex: projeto.cor(f)))).frame(width: 8, height: 8)
                Text(f.rotulo).font(.caption.weight(.semibold)).lineLimit(1)
                if projeto.emDuvida(bloco) {
                    Label("dúvida", systemImage: "questionmark.circle.fill").font(.caption2).foregroundStyle(.yellow)
                }
            }
        }
    }
}

/// Trocar quem fala no bloco selecionado: só nele ou dali até a próxima troca de pessoa.
struct MenuQuemFala: View {
    @Binding var projeto: ProjetoLegenda
    let bloco: BlocoLegenda

    var body: some View {
        Menu {
            Section("Só este bloco") { opcoes(.bloco) }
            Section("Daqui até a próxima troca") { opcoes(.ateATroca) }
        } label: {
            Label("Quem fala: \(projeto.falanteDo(bloco)?.rotulo ?? "ninguém")", systemImage: "person.fill.questionmark")
                .font(.footnote).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 2)
        }
        .buttonStyle(.glass)
    }

    @ViewBuilder private func opcoes(_ alcance: AlcanceFalante) -> some View {
        let atual = projeto.falanteDo(bloco)?.id
        ForEach(projeto.falantes ?? []) { f in
            Button { projeto.trocarFalante(bloco, para: f.id, alcance: alcance) } label: {
                if f.id == atual { Label(f.rotulo, systemImage: "checkmark") } else { Text(f.rotulo) }
            }
        }
        Button("Nova pessoa", systemImage: "person.badge.plus") {
            var p = projeto
            let id = p.novoFalante()
            p.trocarFalante(bloco, para: id, alcance: alcance)
            projeto = p
        }
    }
}

/// Uma identificação em andamento. Fica no editor (não no painel), para continuar ao trocar de aba.
@MainActor @Observable
final class Identificacao {
    private(set) var mensagem = ""
    private(set) var fracao: Double?
    private(set) var rodando = false
    var aviso: String?                   // fica aqui para não se perder se você trocar de aba
    @ObservationIgnored private var tarefa: Task<Void, Never>?

    typealias Avisar = @MainActor (String, Double?) -> Void

    func iniciar(_ trabalho: @escaping @MainActor (@escaping Avisar) async throws -> Void) {
        guard !rodando else { return }
        rodando = true; mensagem = "Preparando"; fracao = nil; aviso = nil
        tarefa = Task { @MainActor in
            do {
                try await trabalho { [weak self] m, f in
                    guard let self, self.rodando, self.tarefa?.isCancelled != true else { return }
                    self.mensagem = m; self.fracao = f
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.aviso = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            }
            self.rodando = false
            self.tarefa = nil
        }
    }

    /// O pacote que separa as vozes só para no fim da parte em que está: a tela mostra que já ouviu.
    func cancelar() {
        guard rodando else { return }
        tarefa?.cancel()
        mensagem = "Cancelando"; fracao = nil
    }
}

// MARK: - as pessoas

/// As pessoas (ouvir, dar nome, juntar), como elas aparecem e a identificação. Serve à legenda (cor e nome no
/// vídeo) e à transcrição (nome no .txt e no .srt).
struct PainelFalantes: View {
    @Binding var projeto: ProjetoLegenda
    @Binding var vozes: Vozes?
    let identificacao: Identificacao
    let naLegenda: Bool
    var temAudio = true
    var ouvir: (Double, Double) -> Void
    /// Separa as vozes do áudio do item. O número é o de pessoas (0 = descobrir).
    var identificar: @MainActor (ProjetoLegenda, Int, SeparadorVozes, @escaping Identificacao.Avisar) async throws -> (projeto: ProjetoLegenda, vozes: Vozes)

    @State private var pessoas = 0
    @State private var separador = SeparadorVozes.novo
    @State private var ouvidas: [Int: Int] = [:]     // qual amostra de cada pessoa toca no próximo toque
    private var aviso: String? {
        get { identificacao.aviso }
        nonmutating set { identificacao.aviso = newValue }
    }
    @State private var confirmar: Confirmacao?

    var body: some View {
        VStack(spacing: 14) {
            if projeto.temFalantes {
                cartaoPessoas
                if projeto.variosFalantes { cartaoAparencia }
            }
            cartaoIdentificar
        }
        .alert("Quem fala", isPresented: Binding(get: { aviso != nil }, set: { if !$0 { aviso = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(aviso ?? "") }
        .confirmar($confirmar)
    }

    // MARK: pessoas

    private var cartaoPessoas: some View {
        let tempos = projeto.tempoDeFala
        let total = max(0.01, tempos.values.reduce(0, +))
        return Cartao(titulo: "Quem é essa voz?", icone: "person.2.wave.2") {
            Text(temAudio ? "Toque em ▶ para ouvir um trecho de cada voz (toque de novo para ouvir outro) e escreva o nome."
                          : "Escreva o nome de cada pessoa.")
                .font(.footnote).foregroundStyle(Tema.texto2)
            ForEach(projeto.falantes ?? []) { f in linha(f, tempos[f.id] ?? 0, total) }
            Button { projeto.novoFalante() } label: {
                Label("Nova pessoa", systemImage: "person.badge.plus").frame(maxWidth: .infinity).padding(.vertical, 2)
            }
            .buttonStyle(.glass)
            if projeto.variosFalantes {
                Text("Achou uma fala com a pessoa errada? Corrija na aba \(naLegenda ? "Blocos" : "Falas"): selecione e toque em “Quem fala”. Depois de corrigir algumas, o app revê o resto pela voz delas.")
                    .font(.footnote).foregroundStyle(Tema.texto2)
                Button { rever() } label: {
                    Label("Rever o resto pelas minhas correções", systemImage: "wand.and.stars").frame(maxWidth: .infinity).padding(.vertical, 2)
                }
                .buttonStyle(.glass)
                .disabled(!projeto.temCorrecoes || (vozes?.falas.isEmpty ?? true))
            }
        }
    }

    private func linha(_ f: Falante, _ tempo: Double, _ total: Double) -> some View {
        HStack(spacing: 10) {
            if naLegenda {
                ColorPicker("Cor de \(f.rotulo)", selection: cor(f), supportsOpacity: false).labelsHidden()
            } else {
                Circle().fill(Color(uiColor: UIColor(hex: projeto.cor(f)))).frame(width: 14, height: 14)
            }
            VStack(alignment: .leading, spacing: 2) {
                TextField(Falante.nomePadrao(f.id), text: nome(f))
                    .font(.subheadline.weight(.semibold))
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                Text(tempo > 0 ? "\(Int((tempo / total * 100).rounded()))% das falas · \(formatarDuracao(tempo) ?? "")" : "Sem nenhuma fala")
                    .font(.caption).foregroundStyle(Tema.texto2)
            }
            if temAudio && tempo > 0 {
                Button { ouvirAmostra(f.id) } label: { Image(systemName: "play.fill").frame(width: 22, height: 22) }
                    .buttonStyle(.glass)
            }
            Menu {
                let outras = (projeto.falantes ?? []).filter { $0.id != f.id }
                if !outras.isEmpty {
                    Section("É a mesma pessoa que…") {
                        ForEach(outras) { o in Button(o.rotulo) { projeto.juntarFalantes(f.id, com: o.id) } }
                    }
                }
                if f.cor != nil {
                    Button("Voltar à cor automática", systemImage: "paintpalette") { mudar(f.id) { $0.cor = nil } }
                }
                if tempo == 0 {
                    Button("Tirar da lista", systemImage: "trash", role: .destructive) {
                        confirmar = Confirmacao(titulo: "Tirar “\(f.rotulo)” da lista?", mensagem: "Nenhuma fala está com esta pessoa.", botao: "Tirar") {
                            projeto.apagarFalanteVazio(f.id)
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 22)
            }
            .buttonStyle(.glass)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.white.opacity(0.05), in: .rect(cornerRadius: 14))
    }

    private func mudar(_ id: Int, _ m: (inout Falante) -> Void) {
        guard let k = projeto.falantes?.firstIndex(where: { $0.id == id }) else { return }
        m(&projeto.falantes![k])
    }

    private func nome(_ f: Falante) -> Binding<String> {
        Binding(get: { projeto.falante(f.id)?.nome ?? "" }, set: { novo in mudar(f.id) { $0.nome = novo } })
    }

    private func cor(_ f: Falante) -> Binding<Color> {
        Binding(get: { Color(uiColor: UIColor(hex: projeto.cor(projeto.falante(f.id) ?? f))) },
                set: { nova in let h = UIColor(nova).hex; mudar(f.id) { $0.cor = h } })
    }

    private func ouvirAmostra(_ id: Int) {
        let a = projeto.amostras(id, vozes)
        guard !a.isEmpty else { return }
        let k = (ouvidas[id] ?? 0) % a.count
        ouvidas[id] = k + 1
        ouvir(a[k].inicio, min(a[k].fim, a[k].inicio + 8))
    }

    private func rever() {
        guard let vozes else { return }
        let n = projeto.reverPelasCorrecoes(vozes)
        aviso = n == 0 ? "Nada mudou: as outras falas já estão com a voz mais parecida."
                       : "\(n) \(n == 1 ? "fala mudou" : "falas mudaram") de pessoa. Se não gostar, toque em Desfazer."
    }

    // MARK: como aparece

    @ViewBuilder private var cartaoAparencia: some View {
        if naLegenda {
            Cartao(titulo: "Na legenda", icone: "captions.bubble") {
                Toggle("Uma cor para cada pessoa", isOn: Binding(get: { projeto.corPorFalante ?? false },
                                                                 set: { projeto.corPorFalante = $0 ? true : nil }))
                escolhaNome("“Fulano:” na frente")
                Text("As cores mudam na lista acima. O nome sai também no .srt; o .txt sempre diz quem fala.")
                    .font(.caption).foregroundStyle(Tema.texto2)
            }
        } else {
            Cartao(titulo: "Nos arquivos", icone: "doc.text") {
                Toggle("“Fulano:” no texto (.txt)", isOn: Binding(get: { projeto.nomeNoTexto ?? true },
                                                                  set: { projeto.nomeNoTexto = $0 ? nil : false }))
                escolhaNome("“Fulano:” no .srt")
                Text("Os arquivos são refeitos quando você fecha esta tela.").font(.caption).foregroundStyle(Tema.texto2)
            }
        }
    }

    private func escolhaNome(_ titulo: String) -> some View {
        HStack {
            Text(titulo)
            Spacer(minLength: 8)
            Picker(titulo, selection: $projeto.modoNome) {
                ForEach(NomeNaLegenda.allCases) { Text($0.rotulo).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }

    // MARK: identificar

    private var cartaoIdentificar: some View {
        Cartao(titulo: projeto.temFalantes ? "Identificar de novo" : "Identificar quem fala", icone: "waveform.badge.magnifyingglass") {
            if identificacao.rodando {
                if let f = identificacao.fracao { ProgressView(value: f).tint(Tema.acento) }
                else { ProgressView().progressViewStyle(.linear).tint(Tema.acento) }
                Text(identificacao.mensagem).font(.footnote).foregroundStyle(Tema.texto2)
                Button("Cancelar") { identificacao.cancelar() }.buttonStyle(.glass)
            } else {
                if temAudio {
                    HStack {
                        Text("Quantas pessoas falam")
                        Spacer(minLength: 8)
                        Picker("Quantas pessoas falam", selection: $pessoas) {
                            Text("Descobrir").tag(0)
                            ForEach(2...10, id: \.self) { n in Text("\(n)").tag(n) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    HStack {
                        Text("Modelo")
                        Spacer(minLength: 8)
                        Picker("Modelo", selection: $separador) {
                            ForEach(SeparadorVozes.allCases) { Text($0.rotulo).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    BotaoPrincipal(titulo: projeto.temFalantes ? "Refazer" : "Identificar", icone: "person.2.wave.2") { comecar() }
                    Text("Separa as vozes no próprio iPhone, sem transcrever de novo." + separador.avisoDeDownload
                         + (projeto.temCorrecoes ? " O que você corrigiu à mão fica como está e serve de referência para o resto." : ""))
                        .font(.caption).foregroundStyle(Tema.texto2)
                    if projeto.temFalantes, let f = feitoCom {
                        Text(f).font(.caption).foregroundStyle(Tema.texto2)
                    }
                } else {
                    Text("O áudio guardado desta transcrição foi apagado, então não dá para separar as vozes. Dá para marcar quem fala à mão.")
                        .font(.footnote).foregroundStyle(Tema.texto2)
                }
                if projeto.temFalantes {
                    Button(role: .destructive) {
                        confirmar = Confirmacao(titulo: "Tirar a identificação?",
                                                mensagem: "Os nomes e as correções saem. O texto e os tempos ficam.", botao: "Tirar") {
                            projeto.tirarFalantes()
                        }
                    } label: {
                        Label("Tirar a identificação", systemImage: "person.slash").frame(maxWidth: .infinity).padding(.vertical, 2)
                    }
                    .buttonStyle(.glass)
                } else {
                    Button { projeto.marcarAMao(); if !naLegenda { projeto.modoNome = .sempre } } label: {
                        Label("Marcar à mão", systemImage: "hand.tap").frame(maxWidth: .infinity).padding(.vertical, 2)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    /// Com o que esta identificação foi feita (as de antes desta versão não dizem).
    private var feitoCom: String? {
        guard let vozes, let s = vozes.separador else { return nil }
        let com = s == "novo" ? "Feito com o modelo novo." : s == "anterior" ? "Feito com o modelo anterior."
            : "Feito pelos canais da gravação: uma pessoa em cada lado."
        return [com, vozes.aviso, vozes.semConferencia.map { "Não deu para conferir frase por frase. (\($0))" }]
            .compactMap { $0 }.joined(separator: " ")
    }

    private func comecar() {
        let antes = projeto, n = pessoas, com = separador
        identificacao.iniciar { avisar in
            let r = try await identificar(antes, n, com, avisar)
            try Task.checkCancellation()
            var achado = r.projeto
            if !antes.temCorrecoes { achado.herdarNomes(de: antes) }       // com correções, cada pessoa já ficou com o seu número
            // só quem fala muda: o texto, os blocos e o estilo são os de agora (podem ter mudado enquanto separava)
            var novo = projeto
            novo.receberFalantes(de: achado)
            if !antes.temFalantes {
                if naLegenda { novo.corPorFalante = novo.variosFalantes ? true : nil } else { novo.modoNome = .sempre }
            }
            projeto = novo
            vozes = r.vozes
            if !novo.variosFalantes {
                aviso = "Só encontrei uma pessoa falando. Se há mais, escolha o número de pessoas e refaça."
            }
        }
    }
}

// MARK: - a tela da transcrição

/// Quem fala numa transcrição: as falas (para ouvir e corrigir) e as pessoas (para dar nome). Ao fechar, o .txt e
/// o .srt são refeitos.
struct EditorFalas: View {
    @Environment(Estudio.self) private var estudio
    @Environment(\.dismiss) private var fechar
    @Environment(\.scenePhase) private var fase
    let item: UUID
    let numero: Int                  // qual arquivo do lote (0 = o único)

    enum Aba: String, CaseIterable { case pessoas = "Quem fala", falas = "Falas" }

    @State private var guardadas: FalasGuardadas?
    @State private var carregado = false
    @State private var projeto = ProjetoLegenda()
    @State private var vozes: Vozes?
    @State private var vozesGuardadas: Vozes?
    private var blocos: [BlocoLegenda] { projeto.blocos }        // nunca guardado: índices velhos fechariam o app
    @State private var identificacao = Identificacao()
    @State private var aba = Aba.pessoas
    @State private var selecionado: Int?
    @State private var editando: Editado?
    @State private var player = AVPlayer()
    @State private var observador: Any?
    @State private var temAudio = false
    @State private var tempo = 0.0
    @State private var duracao = 0.1
    @State private var tocando = false
    @State private var fimDoTrecho: Double?
    // desfazer / refazer
    @State private var passado: [ProjetoLegenda] = []
    @State private var futuro: [ProjetoLegenda] = []
    @State private var ultimoRegistro = Date.distantPast
    @State private var voltando = false

    struct Editado: Identifiable { let id: Int }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !carregado {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if guardadas == nil {
                    ContentUnavailableView("Não encontrei esta transcrição", systemImage: "text.badge.xmark",
                                           description: Text("O .txt e o .srt continuam em Resultados."))
                } else {
                    if temAudio { transporte }
                    Picker("Aba", selection: $aba) { ForEach(Aba.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                        .padding(.horizontal).padding(.vertical, 8)
                    if aba == .pessoas {
                        ScrollView {
                            PainelFalantes(projeto: $projeto, vozes: $vozes, identificacao: identificacao, naLegenda: false,
                                           temAudio: temAudio, ouvir: tocarTrecho, identificar: identificar)
                                .padding(.horizontal).padding(.bottom, 24)
                        }
                    } else {
                        listaDeFalas
                    }
                }
            }
            .telaEscura()
            .navigationTitle(guardadas?.nome ?? "Quem fala")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fechar", systemImage: "xmark") { fechar() } }
                ToolbarItemGroup(placement: .confirmationAction) {
                    Button("Desfazer", systemImage: "arrow.uturn.backward") { desfazer() }.disabled(passado.isEmpty)
                    Button("Refazer", systemImage: "arrow.uturn.forward") { refazer() }.disabled(futuro.isEmpty)
                }
            }
        }
        .task { await carregar() }
        .onChange(of: projeto) { antes, _ in registrar(antes) }
        .onDisappear { encerrar() }
        .onChange(of: fase) { _, nova in if nova == .background { guardar() } }     // fora da tela, o iOS pode fechar o app
        .sheet(item: $editando) { e in
            EditarBlocoLegenda(projeto: projeto, bloco: e.id, salvar: { projeto = $0 },
                               tocar: { b in tocarTrecho(b.inicio, b.fimExibicao) })
        }
        .preferredColorScheme(.dark)
    }

    // MARK: falas

    private var listaDeFalas: some View {
        let blocos = self.blocos
        let atual = PintorLegenda.ativo(blocos, projeto.palavras, em: tempo)?.bloco
        return VStack(spacing: 8) {
            ScrollViewReader { rolo in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(blocos.enumerated()), id: \.element.id) { k, b in linha(b, noAr: tocando && atual == k) }
                    }
                    .padding(.horizontal).padding(.bottom, 12)
                }
                .onChange(of: atual) { _, novo in
                    if tocando, let novo, blocos.indices.contains(novo) {
                        withAnimation { rolo.scrollTo(blocos[novo].id, anchor: .center) }
                    }
                }
                .onChange(of: selecionado) { _, novo in
                    if let novo, !tocando { withAnimation { rolo.scrollTo(novo, anchor: .center) } }
                }
            }
            BarraDeDuvidas(projeto: projeto, blocos: blocos, selecionado: selecionado) { b in
                selecionado = b.id
                if temAudio { tocarTrecho(b.inicio, b.fimExibicao) }
            }
            if let s = selecionado, let b = blocos.first(where: { $0.id == s }) {
                HStack(spacing: 8) {
                    if projeto.temFalantes { MenuQuemFala(projeto: $projeto, bloco: b) }
                    if temAudio {
                        Button { tocarTrecho(b.inicio, b.fimExibicao) } label: { Image(systemName: "play.fill").frame(width: 22, height: 22) }
                            .buttonStyle(.glass)
                    }
                    Button { player.pause(); editando = Editado(id: b.id) } label: { Image(systemName: "pencil").frame(width: 22, height: 22) }
                        .buttonStyle(.glass)
                }
                .padding(.horizontal).padding(.bottom, 8)
            }
        }
    }

    private func linha(_ b: BlocoLegenda, noAr: Bool) -> some View {
        Button {
            selecionado = b.id
            fimDoTrecho = nil
            if temAudio { ir(b.inicio + 0.01) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(Self.relogio(b.inicio)).font(.caption.monospacedDigit()).foregroundStyle(Tema.texto2)
                    .frame(width: 52, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    EtiquetaFalante(projeto: projeto, bloco: b)
                    Text(projeto.texto(b).replacingOccurrences(of: "\n", with: " ")).font(.subheadline).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(selecionado == b.id ? Tema.acento.opacity(0.28) : .white.opacity(noAr ? 0.14 : 0.06), in: .rect(cornerRadius: 14))
            .overlay { if selecionado == b.id { RoundedRectangle(cornerRadius: 14).stroke(Tema.acento, lineWidth: 1) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(b.id)
    }

    // MARK: tocar

    private var transporte: some View {
        HStack(spacing: 12) {
            Button { alternar() } label: { Image(systemName: tocando ? "pause.fill" : "play.fill").frame(width: 26, height: 26) }
                .buttonStyle(.glass)
            Slider(value: Binding(get: { tempo }, set: { ir($0) }), in: 0...duracao).tint(Tema.acento)
            Text(Self.relogio(tempo)).font(.caption.monospacedDigit()).foregroundStyle(Tema.texto2)
        }
        .padding(.horizontal).padding(.top, 8)
    }

    private static func relogio(_ t: Double) -> String {
        let s = Int(max(0, t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    private func alternar() {
        fimDoTrecho = nil
        if tocando { player.pause() } else {
            if tempo >= duracao - 0.05 { ir(0) }
            player.play()
        }
    }

    private func ir(_ t: Double) {
        tempo = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func tocarTrecho(_ ini: Double, _ fim: Double) {
        guard temAudio else { return }
        ir(ini); fimDoTrecho = fim; player.play()
    }

    // MARK: abrir, guardar

    private func carregar() async {
        guard !carregado else { return }
        let id = item, n = numero
        let lidas = await Task.detached(priority: .userInitiated) { (Falas.ler(id, n), Vozes.ler(Falas.vozes(id, n))) }.value
        guard let f = lidas.0 else { carregado = true; return }
        projeto = f.projeto
        guardadas = f
        vozes = lidas.1
        vozesGuardadas = lidas.1
        temAudio = Falas.temAudio(id, n)
        if temAudio {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            let u = Falas.audio(id, n)
            duracao = max(0.1, await AudioUtil.duracao(u) ?? projeto.palavras.last?.fim ?? 0.1)
            player.replaceCurrentItem(with: AVPlayerItem(url: u))
            let tocador = player
            observador = tocador.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 8), queue: DispatchQueue.main) { t in
                let s = CMTimeGetSeconds(t)
                MainActor.assumeIsolated {
                    if s.isFinite { tempo = min(s, duracao) }
                    tocando = tocador.rate != 0
                    if let fim = fimDoTrecho, s >= fim { tocador.pause(); fimDoTrecho = nil }
                }
            }
        }
        carregado = true
    }

    private func identificar(_ p: ProjetoLegenda, _ pessoas: Int, _ separador: SeparadorVozes,
                             _ avisar: @escaping Identificacao.Avisar) async throws -> (projeto: ProjetoLegenda, vozes: Vozes) {
        player.pause()
        let porFrase = guardadas?.porFrase == true
        let canais = vozes?.canais
        return try await estudio.identificarFalantes(p, em: Falas.audio(item, numero), pessoas: pessoas, porFrase: porFrase,
                                                     canais: canais, com: separador, avisar: avisar)
    }

    private func encerrar() {
        player.pause()
        if let observador { player.removeTimeObserver(observador) }
        observador = nil
        identificacao.cancelar()
        guardar()
    }

    private func guardar() {
        guard carregado, var f = guardadas else { return }
        if vozes != vozesGuardadas { vozes?.gravar(Falas.vozes(item, numero)); vozesGuardadas = vozes }
        guard f.projeto != projeto else { return }
        f.projeto = projeto
        guardadas = f
        estudio.salvarFalas(item, numero, f)
    }

    // MARK: desfazer, refazer

    /// Mudanças seguidas (escrever um nome) contam como uma só.
    private func registrar(_ antes: ProjetoLegenda) {
        guard carregado, !antes.palavras.isEmpty else { return }         // vazio: é a própria abertura
        if voltando { voltando = false; return }
        let agora = Date()
        if agora.timeIntervalSince(ultimoRegistro) > 0.7 {
            passado.append(antes)
            if passado.count > 40 { passado.removeFirst() }
        }
        ultimoRegistro = agora
        futuro = []
    }

    private func desfazer() {
        guard let p = passado.popLast() else { return }
        futuro.append(projeto)
        voltando = p != projeto
        ultimoRegistro = .distantPast
        projeto = p
    }

    private func refazer() {
        guard let p = futuro.popLast() else { return }
        passado.append(projeto)
        voltando = p != projeto
        ultimoRegistro = .distantPast
        projeto = p
    }
}

/// "Próxima dúvida": anda pelas falas em que a voz ficou parecida com a de outra pessoa.
struct BarraDeDuvidas: View {
    let projeto: ProjetoLegenda
    let blocos: [BlocoLegenda]
    let selecionado: Int?
    var ir: (BlocoLegenda) -> Void

    var body: some View {
        let duvidas = projeto.variosFalantes ? blocos.filter { projeto.emDuvida($0) } : []
        if !duvidas.isEmpty {
            Button {
                ir(duvidas.first { $0.id > (selecionado ?? -1) } ?? duvidas[0])
            } label: {
                Label("Próxima dúvida (\(duvidas.count))", systemImage: "questionmark.circle")
                    .font(.footnote).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 2)
            }
            .buttonStyle(.glass)
            .padding(.horizontal)
        }
    }
}

// MARK: - no item de Resultados

/// Uma transcrição do item: o nome do arquivo e quem fala nela.
struct LinhaFalas: Identifiable, Equatable {
    struct Pessoa: Equatable, Hashable { var nome: String; var cor: String }
    var id: Int
    var nome: String
    var pessoas: [Pessoa]

    /// Lê do disco (um lote pode ter dezenas de arquivos: chamado fora da tela).
    static func ler(_ item: UUID) -> [LinhaFalas] {
        Falas.numeros(item).compactMap { n in
            guard let f = Falas.ler(item, n) else { return nil }
            let ps = f.projeto.variosFalantes ? (f.projeto.falantes ?? []).map { Pessoa(nome: $0.rotulo, cor: f.projeto.cor($0)) } : []
            return LinhaFalas(id: n, nome: f.nome, pessoas: ps)
        }
    }
}

/// Item "Transcrição" em Resultados: quem fala em cada arquivo e a tela para identificar e corrigir.
struct PainelFalasResultado: View {
    let linhas: [LinhaFalas]
    var abrir: (Int) -> Void

    var body: some View {
        Cartao(titulo: "Quem fala", icone: "person.2.wave.2") {
            if linhas.count == 1, let l = linhas.first {
                if !l.pessoas.isEmpty { pessoas(l) }
                Button { abrir(l.id) } label: {
                    Label(l.pessoas.isEmpty ? "Identificar quem fala" : "Nomes e correções", systemImage: "person.fill.questionmark")
                        .frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.glass)
            } else {
                ForEach(linhas) { l in
                    Button { abrir(l.id) } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(l.nome).font(.subheadline).lineLimit(1).truncationMode(.middle)
                                if l.pessoas.isEmpty { Text("Sem identificação").font(.caption).foregroundStyle(Tema.texto2) }
                                else { pessoas(l) }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Tema.texto2)
                        }
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("Ouça cada voz, dê os nomes, corrija as falas trocadas e escolha se “Fulano:” aparece nos arquivos.")
                .font(.caption).foregroundStyle(Tema.texto2)
        }
    }

    private func pessoas(_ l: LinhaFalas) -> some View {
        HStack(spacing: 10) {
            ForEach(l.pessoas.prefix(4), id: \.self) { p in
                HStack(spacing: 4) {
                    Circle().fill(Color(uiColor: UIColor(hex: p.cor))).frame(width: 8, height: 8)
                    Text(p.nome).lineLimit(1)
                }
            }
            if l.pessoas.count > 4 { Text("+\(l.pessoas.count - 4)") }
        }
        .font(.caption).foregroundStyle(Tema.texto2)
    }
}
