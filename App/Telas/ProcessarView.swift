import SwiftUI

/// Folha que aparece quando chega um link ou arquivo: escolhe o que fazer.
struct ProcessarView: View {
    @Environment(Estudio.self) private var estudio
    @Environment(\.dismiss) private var fechar
    let entrada: Entrada

    var body: some View {
        if case .drive(let l) = entrada {
            NavegadorDrive(link: l, fechar: { fechar() })
                .presentationDetents([.large])
        } else {
            formulario
        }
    }

    private var formulario: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    switch entrada {
                    case .link(let l): PainelLink(link: l, fechar: { fechar() })
                    case .arquivo(let u, let nome): PainelArquivo(arquivo: u, nome: nome, fechar: { fechar() })
                    case .imagens(let us): PainelImagens(arquivos: us, fechar: { fechar() })
                    case .videos(let us): PainelLoteVideos(arquivos: us, fechar: { fechar() })
                    case .drive: EmptyView()
                    }
                }
                .padding()
            }
            .telaEscura()
            .navigationTitle(tituloTela)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar", systemImage: "xmark") {
                        if case .arquivo(let u, _) = entrada { try? FileManager.default.removeItem(at: u) }
                        if case .imagens(let us) = entrada { us.forEach { try? FileManager.default.removeItem(at: $0) } }
                        if case .videos(let us) = entrada { us.forEach { try? FileManager.default.removeItem(at: $0) } }
                        fechar()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private var tituloTela: String {
        if case .link = entrada { return "Link" }
        if case .imagens(let us) = entrada { return us.count == 1 ? "Imagem" : "\(us.count) imagens" }
        if case .videos(let us) = entrada { return "\(us.count) arquivos" }
        return "Arquivo"
    }
}

/// Opções comuns: onde processar e idioma.
struct OpcoesTranscricao: View {
    @Binding var naNuvem: Bool
    @Binding var idioma: String

    var body: some View {
        Toggle(isOn: $naNuvem) {
            Label("Processar na nuvem", systemImage: "cloud.fill")
        }
        Text(naNuvem ? "Envia para a sua nuvem e recebe o resultado aqui."
                     : "Roda no Neural Engine do iPhone, sem internet (a 1ª vez baixa o modelo).")
            .font(.footnote).foregroundStyle(Tema.texto2)
        Picker("Idioma", selection: $idioma) {
            Text("Português").tag("pt")
            Text("Detectar").tag("auto")
        }
        .pickerStyle(.segmented)
    }
}

// MARK: - link

struct PainelLink: View {
    @Environment(Estudio.self) private var estudio
    let link: String
    var fechar: () -> Void

    @State private var info: InfoLink?
    @State private var erro: String?
    @State private var naNuvem = UserDefaults.standard.bool(forKey: "nuvemPorPadrao")
    @State private var idioma = UserDefaults.standard.string(forKey: "idioma") ?? "pt"
    @State private var padrao = PadraoNome.ler(.link)
    @State private var quemFala: Int?

    @State private var gatilho = 0

    private func usar() { PadraoNome.gravar(padrao, .link) }

    var body: some View {
        VStack(spacing: 16) {
            if estudio.logado, let site = SiteConta.para(link: link) {
                // a conta ativa entra na identificação: trocou, identifica de novo com a outra
                LinhaContaLink(site: site) { info = nil; erro = nil; gatilho += 1 }
            }
            conteudo
        }
        .task(id: gatilho) { await identificar() }
    }

    @ViewBuilder private var conteudo: some View {
        Group {
            if let info {
                Cartao {
                    Text(info.titulo).font(.title3.weight(.semibold))
                    HStack(spacing: 8) {
                        if !info.site.isEmpty { Text(info.site) }
                        if !info.autor.isEmpty { Text("·"); Text(info.autor).lineLimit(1) }
                        if let d = formatarDuracao(info.duracao) { Text("·"); Text(d) }
                    }
                    .font(.subheadline).foregroundStyle(Tema.texto2)
                }
                if info.post == true {
                    let n = info.quantidade ?? 1, v = info.videos ?? 0
                    let b = PadraoNome.base(info.titulo, padrao: padrao, data: Date())
                    CartaoNomeSaida(padrao: $padrao, previa: [n == 1 ? b + ".jpg" : b + "-01.jpg, " + b + "-02…"],
                                    nota: "{nome} = começo da legenda do post; {data} e {datahora} = agora.")
                    Cartao(titulo: "Baixar", icone: "arrow.down.circle.fill") {
                        Text(n == 1 ? "1 imagem" : (v == 0 ? "\(n) imagens" : "\(n) arquivos: \(n - v) imagens e \(v) vídeos, na ordem do post"))
                            .font(.subheadline).foregroundStyle(Tema.texto2)
                        BotaoPrincipal(titulo: n == 1 ? "Baixar a imagem" : "Baixar tudo", icone: "square.and.arrow.down") {
                            usar(); estudio.baixarPost(info, padrao: padrao); fechar()
                        }
                    }
                } else {
                let b = PadraoNome.base(info.titulo, padrao: padrao, data: Date())
                CartaoNomeSaida(padrao: $padrao, previa: [b + ".mp4 / .m4a / .txt"],
                                nota: "{nome} = título do vídeo; {data} e {datahora} = agora. Vale para baixar e transcrever.")
                Cartao(titulo: "Baixar", icone: "arrow.down.circle.fill") {
                    GlassEffectContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            Button { usar(); estudio.baixarLink(info, modo: "video", padrao: padrao); fechar() } label: {
                                Label("Vídeo", systemImage: "film").frame(maxWidth: .infinity).padding(.vertical, 6)
                            }
                            .buttonStyle(.glassProminent).tint(Tema.acento)
                            Button { usar(); estudio.baixarLink(info, modo: "audio", padrao: padrao); fechar() } label: {
                                Label("Só o áudio", systemImage: "music.note").frame(maxWidth: .infinity).padding(.vertical, 6)
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
                Cartao(titulo: "Transcrever", icone: "text.quote") {
                    OpcoesTranscricao(naNuvem: $naNuvem, idioma: $idioma)
                    OpcaoQuemFala(pessoas: $quemFala, nota: naNuvem ? OpcaoQuemFala.notaDaNuvem : nil)
                    BotaoPrincipal(titulo: "Transcrever", icone: "text.badge.checkmark") {
                        usar(); estudio.transcreverLink(info, naNuvem: naNuvem, idioma: idioma, padrao: padrao, quemFala: quemFala); fechar()
                    }
                }
                }
            } else if let erro {
                Cartao(titulo: "Não deu para identificar", icone: "exclamationmark.triangle.fill") {
                    Text(erro).foregroundStyle(Tema.texto2)
                    Text(link).font(.footnote.monospaced()).foregroundStyle(Tema.texto2).lineLimit(3)
                    Button("Tentar de novo") { self.erro = nil; Task { await identificar() } }
                        .buttonStyle(.glass)
                }
            } else {
                Cartao {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Identificando o link na nuvem…")
                    }
                    Text(link).font(.footnote.monospaced()).foregroundStyle(Tema.texto2).lineLimit(3)
                }
            }
        }
    }

    private func identificar() async {
        guard info == nil else { return }
        do { info = try await estudio.nuvem.identificar(link: link) }
        catch { erro = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
    }
}

// MARK: - arquivo

struct PainelArquivo: View {
    @Environment(Estudio.self) private var estudio
    let arquivo: URL
    let nome: String
    var fechar: () -> Void

    enum Acao: String, CaseIterable, Identifiable {
        case converter = "Converter", voz = "Tratar voz", transcrever = "Transcrever", legendar = "Legendar", cortar = "Cortar"
        var id: String { rawValue }
    }

    @State private var acao: Acao = .converter
    @State private var duracao: Double?
    @State private var naNuvem = UserDefaults.standard.bool(forKey: "nuvemPorPadrao")
    @State private var idioma = UserDefaults.standard.string(forKey: "idioma") ?? "pt"
    @State private var voz = OpcoesVoz.padrao(.fala)
    @State private var quadra = false
    @State private var padraoTrans = PadraoNome.ler(.transcricao)
    @State private var padraoVoz = PadraoNome.ler(.voz)
    @State private var dataOriginal = Date()
    @State private var temVideo = false
    @State private var presetLegenda = PresetLegenda.todos[0].id
    @State private var quemFala: Int?
    @State private var editor: AberturaEditor?

    private let notaData = "{data} e {datahora} = quando o áudio/vídeo foi gravado (se o arquivo não disser, a data do arquivo)."

    private func nomesVoz(_ b: String) -> [String] {
        let suf = quadra && !naNuvem ? "-quadra" : ""
        return voz.modo == .soVoz ? ["\(b)-voz-tratada\(suf).mp3"]
            : ["\(b)-mix-tratado\(suf).mp3", "\(b)-voz-tratada\(suf).mp3", "\(b)-trilha-separada\(suf).mp3"]
    }

    var body: some View {
        Cartao {
            Label(nome, systemImage: "doc.fill").font(.headline).lineLimit(2)
            if let d = formatarDuracao(duracao) {
                Text(d).font(.subheadline).foregroundStyle(Tema.texto2)
            }
            if temVideo {
                Button { editor = AberturaEditor(fontes: [arquivo], nomes: [nome]) } label: {
                    Label("Abrir no editor", systemImage: "timeline.selection").frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.glass)
            }
        }
        .fullScreenCover(item: $editor) { e in EditorVideoView(aberto: e) { fechar() } }
        .task {
            duracao = await AudioUtil.duracao(arquivo)
            dataOriginal = await DataMidia.ler(arquivo)
            temVideo = ((try? await InfoMidia.ler(arquivo))?.temVideo) ?? false
        }

        Picker("O que fazer", selection: $acao) {
            ForEach(Acao.allCases.filter { $0 != .legendar || temVideo }) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)

        switch acao {
        case .cortar:
            Cartao(titulo: "Corte automático", icone: "scissors") {
                Text("Tira os “é…”, “hã”, pigarros, palavras cortadas e repetições, com o CrisperWhisper na GPU do iPhone (sem internet). Os cortes caem onde o som já acabou.")
                    .font(.footnote).foregroundStyle(Tema.texto2)
                if !ModeloCrisper.pronto {
                    Label("Falta o modelo: baixe em Ajustes › Deixar o app pronto (1,2 GB).", systemImage: "arrow.down.circle")
                        .font(.footnote).foregroundStyle(.orange)
                } else if temVideo {
                    Text("Abre no editor com os cortes propostos marcados em vermelho. Toque numa marca para manter aquele pedaço e depois em “Aplicar cortes”.")
                        .font(.footnote).foregroundStyle(Tema.texto2)
                } else {
                    Text("“Cortar e gravar” já grava o áudio cortado e um texto com o que saiu. “Revisar no editor” mostra os cortes antes.")
                        .font(.footnote).foregroundStyle(Tema.texto2)
                }
            }
            if temVideo {
                BotaoPrincipal(titulo: "Abrir no editor e propor os cortes", icone: "timeline.selection",
                               desativado: !ModeloCrisper.pronto) {
                    editor = AberturaEditor(fontes: [arquivo], nomes: [nome], cortarAoAbrir: true)
                }
            } else {
                BotaoPrincipal(titulo: "Cortar e gravar", icone: "scissors", desativado: !ModeloCrisper.pronto) {
                    estudio.cortarAudio(arquivo, nome: nome, data: dataOriginal); fechar()
                }
                Button { editor = AberturaEditor(fontes: [arquivo], nomes: [nome], cortarAoAbrir: true) } label: {
                    Label("Revisar no editor", systemImage: "timeline.selection").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glass)
                .disabled(!ModeloCrisper.pronto)
            }
        case .converter:
            // "Editar novamente": abre com os ajustes que foram usados
            PainelConverter(arquivo: arquivo, nome: nome, fechar: fechar, inicial: estudio.ajustesGuardados[arquivo.path])
        case .legendar:
            Cartao(titulo: "Legendar o vídeo", icone: "captions.bubble") {
                Text("Transcreve no iPhone guardando o tempo de cada palavra. Quando terminar, abra o item em Resultados para entrar no editor (blocos, texto, estilo, posição) e gravar a legenda no vídeo.")
                    .font(.footnote).foregroundStyle(Tema.texto2)
                Picker("Idioma", selection: $idioma) {
                    Text("Português").tag("pt")
                    Text("Detectar").tag("auto")
                }
                .pickerStyle(.segmented)
                Picker("Começar com o estilo", selection: $presetLegenda) {
                    ForEach(PresetLegenda.comSalvos) { p in Text(p.nome).tag(p.id) }
                }
                OpcaoQuemFala(pessoas: $quemFala, nota: "No editor você dá os nomes e escolhe entre uma cor para cada pessoa e “Fulano:” na frente.")
                Text("Dá para trocar tudo no editor, sem transcrever de novo.").font(.caption).foregroundStyle(Tema.texto2)
            }
            BotaoPrincipal(titulo: "Transcrever para legendar", icone: "captions.bubble.fill") {
                estudio.legendar(arquivo, nome: nome, idioma: idioma, preset: presetLegenda, data: dataOriginal, quemFala: quemFala); fechar()
            }
        case .transcrever:
            Cartao(titulo: "Transcrever", icone: "text.quote") {
                OpcoesTranscricao(naNuvem: $naNuvem, idioma: $idioma)
                OpcaoQuemFala(pessoas: $quemFala, nota: naNuvem ? OpcaoQuemFala.notaDaNuvem : nil)
                Text(quemFala == nil ? "Sai o texto completo (.txt) e a legenda com tempos (.srt)."
                                     : "Sai o texto completo (.txt) e a legenda com tempos (.srt), com o nome de quem fala.")
                    .font(.footnote).foregroundStyle(Tema.texto2)
            }
            let bt = PadraoNome.base(nome, padrao: padraoTrans, data: dataOriginal)
            CartaoNomeSaida(padrao: $padraoTrans, previa: [bt + ".txt", bt + ".srt"], nota: notaData)
            BotaoPrincipal(titulo: "Transcrever", icone: "text.badge.checkmark") {
                PadraoNome.gravar(padraoTrans, .transcricao)
                estudio.transcrever(arquivo, nome: nome, naNuvem: naNuvem, idioma: idioma,
                                    padrao: padraoTrans, data: dataOriginal, quemFala: quemFala); fechar()
            }
        case .voz:
            Cartao(titulo: "Tratar voz", icone: "waveform") {
                Picker("Tipo de áudio", selection: Binding(get: { voz.modo }, set: { voz = OpcoesVoz.padrao($0) })) {
                    ForEach(OpcoesVoz.Modo.allCases) { Text($0.nome).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Tirar eco", isOn: $voz.eco)
                Toggle("Clareza da fala", isOn: $voz.clareza)
                if voz.modo != .soVoz {
                    Picker("Voz à frente no mix", selection: $voz.vozFrente) {
                        Text("Igual ao original").tag(0)
                        Text("+3 dB").tag(3)
                        Text("+6 dB").tag(6)
                    }
                }
                Picker("Onde vai tocar", selection: $quadra) {
                    Text("Padrão").tag(false)
                    Text("Quadra / ginásio").tag(true)
                }
                .disabled(naNuvem)
                if quadra && !naNuvem {
                    Text("Para som de PA em quadra: mono, sem graves abaixo de 110 Hz e clareza sem compressor.")
                        .font(.footnote).foregroundStyle(Tema.texto2)
                }
                Toggle(isOn: $naNuvem) {
                    Label("Processar na nuvem", systemImage: "cloud.fill")
                }
                Text(naNuvem ? "Envia para a sua nuvem e recebe os MP3 aqui (a opção Quadra ainda não existe na nuvem)."
                             : ModelosVoz.prontos ? "Roda no iPhone, sem internet. Deixe o app aberto até terminar."
                             : "Roda no iPhone. A 1ª vez baixa e prepara os modelos de voz (580 MB, uma vez só).")
                    .font(.footnote).foregroundStyle(Tema.texto2)
            }
            CartaoNomeSaida(padrao: $padraoVoz,
                            previa: nomesVoz(PadraoNome.base(nome, padrao: padraoVoz, data: dataOriginal)), nota: notaData)
            BotaoPrincipal(titulo: "Tratar voz", icone: "wand.and.stars") {
                PadraoNome.gravar(padraoVoz, .voz)
                estudio.tratarVoz(arquivo, nome: nome, opcoes: voz, quadra: quadra && !naNuvem, naNuvem: naNuvem,
                                  padrao: padraoVoz, data: dataOriginal); fechar()
            }
        }
    }
}
