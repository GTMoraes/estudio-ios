import SwiftUI

@main
struct EstudioApp: App {
    @State private var estudio = Estudio()
    @Environment(\.scenePhase) private var fase

    init() { PreparoNoturno.registrar() }

    var body: some Scene {
        WindowGroup {
            RaizView()
                .environment(estudio)
                .preferredColorScheme(.dark)
                .tint(Tema.acento)
                .onOpenURL { if !Atualizacao.shared.abriu($0) { estudio.abrir($0) } }
                .onAppear {
                    ligarAtualizacao()
                    estudio.retomar()
                    estudio.lerCaixa()
                    Preparacao.shared.conferir(estudio)
                }
                .onChange(of: fase) { _, nova in
                    Atualizacao.shared.faseMudou(nova)
                    switch nova {
                    case .active: estudio.faseMudou(ativo: true); estudio.lerCaixa(); Preparacao.shared.conferir(estudio)
                    case .background: estudio.faseMudou(ativo: false); Preparacao.shared.saiuDaTela(); PreparoNoturno.agendar()
                    default: break                 // .inactive (Central de Controle etc.): segue rodando
                    }
                }
        }
    }

    /// A instalação fecha o app: só com nada rodando nem aberto (inclusive o que está na nuvem ou na fila).
    private func ligarAtualizacao() {
        let estudio = estudio
        Atualizacao.shared.avisar = { estudio.aviso = $0 }
        Atualizacao.shared.ocupado = {
            // refazer os modelos sozinho não conta: a atualização joga essa compilação fora do mesmo jeito
            estudio.trabalhando || estudio.entrada != nil || estudio.editoresAbertos > 0 || CopiaEmCurso.shared.rodando
                || (estudio.editorNaVez && !Preparacao.shared.automatica)
        }
        Atualizacao.shared.antesDeFechar = { Preparacao.shared.saiuDaTela(); PreparoNoturno.agendar() }
        Task { await Atualizacao.shared.procurar() }
    }
}

struct RaizView: View {
    @Environment(Estudio.self) private var estudio

    var body: some View {
        @Bindable var e = estudio
        TabView(selection: $e.abaSelecionada) {
            Tab("Novo", systemImage: "plus.circle.fill", value: 0) {
                NovoView()
            }
            Tab("Resultados", systemImage: "tray.full.fill", value: 1) {
                ResultadosView()
            }
            Tab("Ajustes", systemImage: "gearshape.fill", value: 2) {
                AjustesView()
            }
        }
        .sheet(item: $e.entrada, onDismiss: { estudio.entradaConcluida() }) { entrada in
            ProcessarView(entrada: entrada)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if estudio.processandoLocal { AvisoProcessando() }
                else if Preparacao.shared.automatica { AvisoPreparando() }
                FaixaAtualizacao()
            }
        }
        .alert("Aviso", isPresented: Binding(get: { estudio.aviso != nil }, set: { if !$0 { estudio.aviso = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(estudio.aviso ?? "")
        }
        .alert(estudio.interrompidos.count == 1 ? "1 trabalho foi interrompido" : "\(estudio.interrompidos.count) trabalhos foram interrompidos",
               isPresented: Binding(get: { !estudio.interrompidos.isEmpty && estudio.aviso == nil },
                                    set: { if !$0 { estudio.interrompidos = [] } })) {
            Button("Continuar") { estudio.continuarInterrompidos() }
            Button("Depois", role: .cancel) { estudio.interrompidos = [] }
        } message: {
            Text("O app foi fechado enquanto processava. Dá para continuar de onde parou (também pelo botão Continuar em Resultados).")
        }
    }
}

/// Faixa no topo enquanto o app refaz sozinho a compilação dos modelos, depois de uma atualização.
struct AvisoPreparando: View {
    @State private var prep = Preparacao.shared

    var body: some View {
        let atual = Preparacao.Parte.allCases.first { prep.andamento[$0] != nil }
        HStack(spacing: 10) {
            ProgressView()
            VStack(alignment: .leading, spacing: 1) {
                Text("Refazendo os modelos depois da atualização").font(.footnote.weight(.semibold))
                Text((atual.map { prep.titulo($0) + ". " } ?? "") + "Leva alguns minutos; pode usar o app. O que você pedir entra na fila.")
                    .font(.caption2).foregroundStyle(Tema.texto2).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }
}

/// Faixa no topo enquanto algo é processado no iPhone.
struct AvisoProcessando: View {
    @Environment(Estudio.self) private var estudio

    private var soImagens: Bool {
        let ativos = estudio.historico.itens.filter {
            (!$0.naNuvem || $0.convertendoLocal == true) && $0.estado == .processando && estudio.rodando($0.id)
        }
        return !ativos.isEmpty && ativos.allSatisfy { $0.retomada?.tipo == .imagens }        // GIF e WebP de vídeo não seguem
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: soImagens ? "photo.stack" : "exclamationmark.triangle.fill")
                .foregroundStyle(soImagens ? Tema.acento : .yellow)
            VStack(alignment: .leading, spacing: 1) {
                Text(soImagens ? "Convertendo imagens" : "Processando no iPhone: não troque de app")
                    .font(.footnote.weight(.semibold))
                Text(soImagens ? "Pode sair: continua em segundo plano, com o progresso na tela bloqueada."
                               : "Fora do Estúdio o processamento pausa. A tela fica acesa até terminar.")
                    .font(.caption2).foregroundStyle(Tema.texto2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }
}
