import SwiftUI
import UniformTypeIdentifiers

/// Ajustes › "Cópia do histórico": exporta para uma pasta do app Arquivos e traz de volta.
struct CartaoCopia: View {
    @Environment(Estudio.self) private var estudio
    @State private var copia = CopiaEmCurso.shared
    @State private var tamanhos: CopiaHistorico.Tamanhos?
    @State private var originais = true
    @State private var modelos = false
    @State private var escolhendo = false
    @State private var importando = false        // um seletor só serve aos dois botões
    @State private var examinando = false
    @State private var aviso: String?
    @State private var confirmar: Confirmacao?

    var body: some View {
        Cartao(titulo: "Cópia do histórico", icone: "externaldrive.badge.timemachine") {
            Text("Copia Resultados para uma pasta do app Arquivos: os arquivos prontos, os projetos de legenda, quem fala, os estilos, os presets e os ajustes. Serve para guardar fora do app e para levar tudo a outra instalação do Estúdio. Senhas e chaves não vão.")
                .font(.footnote).foregroundStyle(Tema.texto2)
            if let t = copia.titulo {
                ProgressView(value: copia.fracao).tint(Tema.acento)
                Text("\(t)… \(Int(copia.fracao * 100))%. Mantenha o app aberto até terminar.")
                    .font(.footnote).foregroundStyle(Tema.texto2)
                Button("Cancelar") { copia.cancelar() }.buttonStyle(.glass)
            } else {
                Toggle("Vídeos originais das legendas\(peso(tamanhos?.originais))", isOn: $originais)
                Toggle("Modelos baixados\(peso(tamanhos?.modelos))", isOn: $modelos)
                Text("Sem os vídeos originais, a legenda de um vídeo que veio pelo Compartilhar não abre mais no editor. Com os modelos, a outra instalação não precisa baixar tudo de novo.")
                    .font(.caption).foregroundStyle(Tema.texto2)
                if let t = tamanhos {
                    Text("Tamanho da cópia: \(bytes(t.historico + (originais ? t.originais : 0) + (modelos ? t.modelos : 0)))").font(.subheadline)
                }
                HStack(spacing: 12) {
                    Button { importando = false; escolhendo = true } label: {
                        Label("Exportar", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.glassProminent).tint(Tema.acento)
                    Button { importando = true; escolhendo = true } label: {
                        Label(examinando ? "Abrindo…" : "Importar", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .buttonStyle(.glass)
                    .disabled(examinando)
                }
                Text("Ao exportar, escolha ou crie uma pasta fora do Estúdio (em “No meu iPhone” ou no iCloud Drive).")
                    .font(.caption).foregroundStyle(Tema.texto2)
            }
        }
        .fileImporter(isPresented: $escolhendo, allowedContentTypes: [.folder], allowsMultipleSelection: false) { r in
            guard case .success(let urls) = r, let u = urls.first else { return }
            let trazer = importando
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 600_000_000)       // o seletor ainda está fechando
                if trazer { abrir(u) } else {
                    copia.exportar(estudio, para: u, originais: originais, modelos: modelos) { m in aviso = m }
                }
            }
        }
        .alert("Cópia do histórico", isPresented: Binding(get: { aviso != nil }, set: { if !$0 { aviso = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(aviso ?? "") }
        .confirmar($confirmar)
        .task(id: copia.rodando) { if !copia.rodando { await medir() } }
    }

    private func abrir(_ u: URL) {
        examinando = true
        let jaTem = Set(estudio.historico.itens.map(\.id))
        Task { @MainActor in
            defer { examinando = false }
            do {
                let a = try await Task.detached(priority: .userInitiated) { try CopiaHistorico.examinar(u) }.value
                let novos = a.itens.filter { !jaTem.contains($0.id) }.count
                let repetidos = a.itens.count - novos
                var m = "Cópia de \(a.manifesto.criada.formatted(.dateTime.day().month(.wide).year().hour().minute())), com \(bytes(a.manifesto.bytes))."
                if repetidos > 0 { m += " \(repetidos) já \(repetidos == 1 ? "está" : "estão") aqui e não mudam." }
                if a.temModelos { m += " Traz também os modelos que faltam neste app." }
                confirmar = Confirmacao(titulo: novos == 0 ? "Trazer o que falta desta cópia?" : "Trazer \(novos) \(novos == 1 ? "resultado" : "resultados")?",
                                        mensagem: m, botao: "Importar", destrutivo: false) {
                    copia.importar(estudio, a, escolhida: u) { r in aviso = r }
                }
            } catch {
                aviso = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func medir() async {
        let itens = estudio.historico.itens
        tamanhos = await Task.detached(priority: .utility) { CopiaHistorico.medir(itens) }.value
    }

    private func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    private func peso(_ b: Int64?) -> String { b.map { " (\(bytes($0)))" } ?? "" }
}
