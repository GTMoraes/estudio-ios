import Foundation
import AVFoundation
import CoreMedia
import MediaToolbox
import UIKit

// MARK: - projeto

/// Um pedaço de um dos vídeos de origem, numa posição da linha do tempo.
struct TrechoEdicao: Codable, Identifiable, Equatable {
    var id = UUID()
    var fonte: Int                 // índice em `ProjetoEdicao.fontes`
    var inicio: Double             // segundos no arquivo de origem
    var fim: Double
    var velocidade: Double = 1     // 0,25 … 4 (o tom da voz é mantido)
    var volume: Double = 1         // ganho de amplitude: 0 = mudo, 1 = original, até ~3,16 (+10 dB); ver EscalaVolume
    /// Onde o trecho começa na linha do tempo (nil = logo depois do anterior: projetos da 0.19.0).
    var posicao: Double?
    /// Recorte de quando o trecho foi criado/dividido: as alças grudam aqui com o ímã ligado.
    var corteInicio: Double?
    var corteFim: Double?

    var duracaoOrigem: Double { max(0, fim - inicio) }
    var duracao: Double { duracaoOrigem / max(0.1, velocidade) }
    var naLinha: Double { posicao ?? 0 }
    var fimNaLinha: Double { naLinha + duracao }
}

/// A edição inteira: os vídeos usados e os trechos. Fica guardada no resultado para
/// "Editar de novo" (os vídeos vão para Originais/<id>).
struct ProjetoEdicao: Codable, Equatable {
    var fontes: [String]           // nomes dos arquivos (na pasta de trabalho / Originais)
    var trechos: [TrechoEdicao]

    /// Fim do último trecho (espaço vazio depois dele não conta).
    var duracao: Double { Self.posicionados(trechos).map { $0.fimNaLinha }.max() ?? 0 }

    /// Trechos com posição definida (os sem posição vão logo depois do anterior), na ordem da linha do tempo.
    static func posicionados(_ t: [TrechoEdicao]) -> [TrechoEdicao] {
        var fim = 0.0
        let comPos = t.map { x -> TrechoEdicao in
            var y = x
            if y.posicao == nil { y.posicao = fim }
            if y.corteInicio == nil { y.corteInicio = y.inicio }
            if y.corteFim == nil { y.corteFim = y.fim }
            fim = max(fim, y.fimNaLinha)
            return y
        }
        return comPos.sorted { $0.naLinha < $1.naLinha }
    }

    /// Há algum espaço vazio entre (ou antes dos) trechos?
    static func temEspacos(_ t: [TrechoEdicao]) -> Bool {
        var fim = 0.0
        for x in posicionados(t) {
            if x.naLinha - fim > 0.02 { return true }
            fim = max(fim, x.fimNaLinha)
        }
        return false
    }
}

enum ModoGravacaoEdicao: String, Codable, CaseIterable, Identifiable {
    case video, separados, audio, semRecodificar
    var id: String { rawValue }
    var nome: String {
        switch self {
        case .video: return "Um vídeo"
        case .separados: return "Cada trecho"
        case .audio: return "Só o áudio"
        case .semRecodificar: return "Sem regravar"
        }
    }
}

// MARK: - montagem (a mesma para a prévia e para a gravação)

/// Monta os trechos numa composição única: uma trilha de vídeo e uma de áudio, cada trecho na sua
/// posição e com a sua velocidade; espaço vazio = tela preta e silêncio. O primeiro vídeo define o
/// formato (os outros entram inteiros, centrados, com barras pretas se a proporção for outra).
/// Volume: trecho mudo nem leva o som; os outros volumes vão em `ganhos`, aplicados pelo
/// `ProcessadorGanho` nas amostras (gravação) e num tap do mixer (prévia).
struct MontagemEdicao {
    let composicao: AVMutableComposition
    let video: AVMutableCompositionTrack?
    let audio: AVMutableCompositionTrack?
    let videoComposition: AVMutableVideoComposition?
    let audioMix: AVMutableAudioMix?
    let ganhos: [GanhoAudio]
    /// "Caber com fundo desfocado": onde cada trecho fica na tela (FundoDesfocado.swift). Vazio nos outros casos.
    let areas: [AreaDoTrecho]
    let duracao: Double
    let temEspacos: Bool

    /// Tamanho de exibição (já girado) de um vídeo.
    static func tamanhoExibicao(_ asset: AVAsset) async throws -> CGSize? {
        guard let v = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (tam, t) = try await v.load(.naturalSize, .preferredTransform)
        let r = CGRect(origin: .zero, size: tam).applying(t)
        return CGSize(width: abs(r.width), height: abs(r.height))
    }

    /// Onde o quadro de um trecho (W × H, já girado) cai na tela. quadro: o tamanho do primeiro vídeo, sobre o qual o
    /// enquadramento foi desenhado. A área é a parte da tela que o trecho ocupa (o resto é preto).
    static func colocar(_ W: CGFloat, _ H: CGFloat, na tela: CGSize, quadro: CGSize, _ e: Enquadramento?) -> (CGAffineTransform, CGRect) {
        /// Inteiro dentro de uma área, centrado. Com a mesma proporção, preenche (o arredondamento para par deixaria ~1 px).
        func inteiro(em a: CGSize) -> CGAffineTransform {
            if abs(W / H - a.width / a.height) < 0.01 { return CGAffineTransform(scaleX: a.width / W, y: a.height / H) }
            let s = min(a.width / W, a.height / H)
            return CGAffineTransform(scaleX: s, y: s)
                .concatenating(CGAffineTransform(translationX: (a.width - W * s) / 2, y: (a.height - H * s) / 2))
        }
        /// O pedaço `r` de um quadro w × h ocupa a tela toda.
        func recortar(_ r: Recorte, _ w: CGFloat, _ h: CGFloat) -> CGAffineTransform {
            CGAffineTransform(translationX: -CGFloat(r.x) * w, y: -CGFloat(r.y) * h)
                .concatenating(CGAffineTransform(scaleX: tela.width / max(1, CGFloat(r.largura) * w),
                                                 y: tela.height / max(1, CGFloat(r.altura) * h)))
        }
        let toda = CGRect(origin: .zero, size: tela)
        switch e?.modo {
        case .preencher?:
            // trecho de outro formato: o mesmo ponto e o mesmo tamanho relativo, na proporção do resultado
            let r = e!.adaptado(de: (Double(quadro.width), Double(quadro.height)), para: (Double(W), Double(H))).recorte
            return (recortar(r, W, H), toda)
        case .livre?:
            return (inteiro(em: quadro).concatenating(recortar(e!.recorte, quadro.width, quadro.height)), toda)
        case .desfocar?:
            guard abs(W / H - tela.width / tela.height) >= 0.01 else { return (inteiro(em: tela), toda) }
            // em pixels pares: a parte do vídeo é copiada sem conta nenhuma e a cor vem de dois em dois pixels
            let s = min(tela.width / W, tela.height / H)
            func par(_ x: CGFloat) -> CGFloat { (x / 2).rounded() * 2 }
            let w = min(tela.width, max(2, par(W * s))), h = min(tela.height, max(2, par(H * s)))
            let a = CGRect(x: par((tela.width - w) / 2), y: par((tela.height - h) / 2), width: w, height: h)
            return (CGAffineTransform(scaleX: w / W, y: h / H).concatenating(CGAffineTransform(translationX: a.minX, y: a.minY)), a)
        default:
            return (inteiro(em: tela), toda)
        }
    }

    /// `tela`: tamanho do resultado. `fpsGrade`: nil = prévia (1/fps); com valor = gravação
    /// (o tempo dos quadros vem da própria trilha, como na conversão; com espaços vazios, grade fixa).
    /// `quadro`: tamanho do primeiro vídeo, quando há enquadramento.
    static func montar(fontes: [URL], trechos: [TrechoEdicao], tela: CGSize, fps: Double,
                       cor: [String: String]?, fpsGrade: Double? = nil,
                       enquadramento: Enquadramento? = nil, quadro: CGSize? = nil) async throws -> MontagemEdicao {
        let lista = ProjetoEdicao.posicionados(trechos).filter { $0.duracaoOrigem > 0.01 }
        guard !lista.isEmpty else { throw ErroApp("A edição está vazia.") }
        let comp = AVMutableComposition()
        let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        let ts: CMTimeScale = 600
        var fimV = CMTime.zero, fimA = CMTime.zero      // onde cada trilha termina agora
        var transformacoes: [(CMTime, CGAffineTransform)] = []
        var areas: [AreaDoTrecho] = []
        var ganhos: [GanhoAudio] = []
        var temVideo = false, temAudio = false
        var assets: [Int: AVURLAsset] = [:]

        /// Completa a trilha com vazio até `t` (só se ela terminar antes).
        func completar(_ trilha: AVMutableCompositionTrack, _ fim: inout CMTime, ate t: CMTime) {
            if CMTimeCompare(t, fim) > 0 {
                trilha.insertEmptyTimeRange(CMTimeRange(start: fim, end: t))
                fim = t
            }
        }

        for t in lista {
            guard t.fonte >= 0 && t.fonte < fontes.count else { continue }
            let asset = assets[t.fonte] ?? AVURLAsset(url: fontes[t.fonte])
            assets[t.fonte] = asset
            let faixa = CMTimeRange(start: CMTime(seconds: t.inicio, preferredTimescale: ts),
                                    end: CMTime(seconds: t.fim, preferredTimescale: ts))
            guard CMTimeCompare(faixa.duration, .zero) > 0 else { continue }
            // a posição nunca volta para antes do que já foi montado
            var cursor = CMTime(seconds: t.naLinha, preferredTimescale: ts)
            let ocupado = CMTimeMaximum(fimV, fimA)
            if CMTimeCompare(cursor, ocupado) < 0 { cursor = ocupado }
            var area: CGRect?

            if let v = try await asset.loadTracks(withMediaType: .video).first, let cv {
                let existe = try await v.load(.timeRange)
                let r = CMTimeRangeGetIntersection(faixa, otherRange: existe)
                if CMTimeCompare(r.duration, .zero) > 0 {
                    let em = CMTimeAdd(cursor, CMTimeSubtract(r.start, faixa.start))
                    completar(cv, &fimV, ate: em)
                    try cv.insertTimeRange(r, of: v, at: em)
                    fimV = CMTimeAdd(em, r.duration)
                    temVideo = true
                    // gira, encaixa no formato do resultado e centraliza
                    let (tam, pt) = try await v.load(.naturalSize, .preferredTransform)
                    let ex = CGRect(origin: .zero, size: tam).applying(pt)
                    let W = max(abs(ex.width), 1), H = max(abs(ex.height), 1)
                    let base = pt.concatenating(CGAffineTransform(translationX: -ex.minX, y: -ex.minY))
                    let (pos, a) = colocar(W, H, na: tela, quadro: quadro ?? CGSize(width: W, height: H), enquadramento)
                    transformacoes.append((cursor, base.concatenating(pos)))
                    area = a
                }
            }
            // mudo: o som do trecho nem entra (silêncio garantido)
            if t.volume > 0.001, let a = try await asset.loadTracks(withMediaType: .audio).first, let ca {
                let existe = try await a.load(.timeRange)
                let r = CMTimeRangeGetIntersection(faixa, otherRange: existe)
                if CMTimeCompare(r.duration, .zero) > 0 {
                    let em = CMTimeAdd(cursor, CMTimeSubtract(r.start, faixa.start))
                    completar(ca, &fimA, ate: em)
                    try ca.insertTimeRange(r, of: a, at: em)
                    fimA = CMTimeAdd(em, r.duration)
                    temAudio = true
                }
            }
            let v = max(0.1, t.velocidade)
            let novo = CMTimeMultiplyByFloat64(faixa.duration, multiplier: 1.0 / v)
            if abs(t.velocidade - 1) > 0.001 {
                comp.scaleTimeRange(CMTimeRange(start: cursor, duration: faixa.duration), toDuration: novo)
                // o fim de cada trilha dentro do trecho encolhe/estica junto
                func reescala(_ f: CMTime) -> CMTime {
                    guard CMTimeCompare(f, cursor) > 0 else { return f }
                    return CMTimeAdd(cursor, CMTimeMultiplyByFloat64(CMTimeSubtract(f, cursor), multiplier: 1.0 / v))
                }
                fimV = reescala(fimV); fimA = reescala(fimA)
            }
            if enquadramento?.modo == .desfocar, let area {
                areas.append(AreaDoTrecho(inicio: cursor, fim: CMTimeAdd(cursor, novo), area: area))
            }
            if t.volume > 0.001 && abs(t.volume - 1) > 0.001 {
                let ini = CMTimeGetSeconds(cursor)
                ganhos.append(GanhoAudio(inicio: ini, fim: ini + CMTimeGetSeconds(novo), ganho: Float(t.volume)))
            }
        }
        guard temVideo || temAudio else { throw ErroApp("Os trechos escolhidos estão vazios.") }
        if !temVideo, let cv { comp.removeTrack(cv) }
        if !temAudio, let ca { comp.removeTrack(ca) }
        let espacos = ProjetoEdicao.temEspacos(lista)

        var vc: AVMutableVideoComposition?
        if temVideo, let cv {
            let c = AVMutableVideoComposition()
            let instr = AVMutableVideoCompositionInstruction()
            instr.timeRange = CMTimeRange(start: .zero, duration: comp.duration)
            instr.backgroundColor = UIColor.black.cgColor
            let camada = AVMutableVideoCompositionLayerInstruction(assetTrack: cv)
            for (t, tr) in transformacoes { camada.setTransform(tr, at: t) }
            instr.layerInstructions = [camada]
            c.instructions = [instr]
            c.renderSize = tela
            if let fpsGrade {
                if espacos {
                    // nos espaços a trilha não tem quadros: a grade fixa (2× o fps) desenha o preto
                    c.frameDuration = ConversorVideo.duracaoDoQuadro(fpsGrade)
                } else {
                    c.sourceTrackIDForFrameTiming = cv.trackID
                    c.frameDuration = ConversorVideo.duracaoDoQuadro(fpsGrade)
                }
            } else {
                c.frameDuration = ConversorVideo.duracaoDoQuadro(fps)
            }
            if let cor {
                c.colorPrimaries = cor[AVVideoColorPrimariesKey]
                c.colorTransferFunction = cor[AVVideoTransferFunctionKey]
                c.colorYCbCrMatrix = cor[AVVideoYCbCrMatrixKey]
            }
            vc = c
        }
        // prévia: o som passa pelo mesmo processador da gravação (volume e limitador). Se o tap não
        // for criado, rampas do mixer (sem aumento acima de 100%).
        var mix: AVMutableAudioMix?
        if temAudio, let ca, !ganhos.isEmpty {
            if let m = ProcessadorGanho(ganhos).mixPrevia(trilha: ca) {
                mix = m
            } else {
                let p = AVMutableAudioMixInputParameters(track: ca)
                for g in ganhos {
                    let v = min(1, g.ganho)
                    p.setVolumeRamp(fromStartVolume: v, toEndVolume: v,
                                    timeRange: CMTimeRange(start: CMTime(seconds: g.inicio, preferredTimescale: ts),
                                                           end: CMTime(seconds: g.fim, preferredTimescale: ts)))
                    // depois do trecho o volume volta a 100% (o último valor do mixer continuaria valendo)
                    if !ganhos.contains(where: { abs($0.inicio - g.fim) < 0.001 }) {
                        p.setVolume(1, at: CMTime(seconds: g.fim, preferredTimescale: ts))
                    }
                }
                let m = AVMutableAudioMix()
                m.inputParameters = [p]
                mix = m
            }
        }
        return MontagemEdicao(composicao: comp, video: temVideo ? cv : nil, audio: temAudio ? ca : nil,
                              videoComposition: vc, audioMix: mix, ganhos: ganhos, areas: areas,
                              duracao: CMTimeGetSeconds(comp.duration), temEspacos: espacos)
    }
}

/// Volume de um intervalo da edição (segundos no resultado). `ganho` é de amplitude (1 = original).
struct GanhoAudio: Sendable {
    let inicio: Double
    let fim: Double
    let ganho: Float
}

/// Escala do volume no editor. A porcentagem segue o ouvido: cada 10 dB soa como o dobro (ou a metade)
/// do volume, então 50% = -10 dB, 25% = -20 dB e 200% = +10 dB. `TrechoEdicao.volume` guarda o ganho
/// de amplitude correspondente (projetos antigos continuam valendo: 0,5 lá aparece como 66% aqui).
enum EscalaVolume {
    static let maximo = 2.0                                  // 200% = +10 dB

    static func decibeis(porcento s: Double) -> Double { 10 * log2(max(s, 1e-6)) }
    static func ganho(porcento s: Double) -> Double { s < 0.005 ? 0 : pow(10, decibeis(porcento: s) / 20) }
    static func porcento(ganho g: Double) -> Double { g < 1e-6 ? 0 : pow(2, 20 * log10(g) / 10) }

    static func texto(porcento s: Double) -> String {
        if s < 0.005 { return "Mudo" }
        let db = decibeis(porcento: s)
        let dbTexto = abs(db) < 0.05 ? "0 dB" : String(format: "%+.1f dB", db).replacingOccurrences(of: ".", with: ",")
        return "\(Int((s * 100).rounded()))% · \(dbTexto)"
    }
    static func texto(ganho g: Double) -> String { texto(porcento: porcento(ganho: g)) }
}

/// Aplica o volume de cada intervalo. Onde o volume passa de 100%, um limitador segura os picos em
/// -0,3 dBFS (ataque imediato, soltura de ~80 ms) para o som aumentado não estourar; fora desses
/// intervalos o som só é multiplicado. Guarda o estado do limitador entre um bloco e outro: um
/// processador por gravação (ou por prévia).
final class ProcessadorGanho: @unchecked Sendable {
    let ganhos: [GanhoAudio]
    private var envelope: Float = 1
    private static let teto: Float = 0.966

    init(_ ganhos: [GanhoAudio]) { self.ganhos = ganhos.sorted { $0.inicio < $1.inicio } }

    func reiniciar() { envelope = 1 }

    /// `ler(quadro, canal)` / `gravar(quadro, canal, valor)` em -1…1.
    @inline(__always)
    func processar(t0: Double, taxa: Double, quadros n: Int, canais: Int,
                   ler: (Int, Int) -> Float, gravar: (Int, Int, Float) -> Void) {
        let t1 = t0 + Double(n) / taxa
        let aqui = ganhos.filter { $0.fim > t0 && $0.inicio < t1 }
        guard !aqui.isEmpty, canais > 0 else { envelope = 1; return }
        let soltura = Float(1 - exp(-1 / (0.08 * taxa)))
        var j = 0
        var y = [Float](repeating: 0, count: canais)
        for i in 0..<n {
            let t = t0 + Double(i) / taxa
            while j < aqui.count && t >= aqui[j].fim { j += 1 }
            guard j < aqui.count, t >= aqui[j].inicio else { envelope = 1; continue }
            let g = aqui[j].ganho
            var pico: Float = 0
            for c in 0..<canais { y[c] = ler(i, c) * g; pico = max(pico, abs(y[c])) }
            if g > 1.0001 {
                let alvo = pico > Self.teto ? Self.teto / pico : 1
                if alvo < envelope { envelope = alvo } else { envelope += (alvo - envelope) * soltura }
                for c in 0..<canais { y[c] *= envelope }
            } else {
                envelope = 1
            }
            for c in 0..<canais { gravar(i, c, y[c]) }
        }
    }

    /// Gravação: amostras PCM intercaladas, de 16 bits ou de 32 com vírgula. Sem nada a mudar, devolve a mesma.
    func aplicar(em sb: CMSampleBuffer) -> CMSampleBuffer {
        guard !ganhos.isEmpty,
              let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee,
              let bloco = CMSampleBufferGetDataBuffer(sb) else { return sb }
        let virgula = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard asbd.mBitsPerChannel == (virgula ? 32 : 16) else { return sb }
        let n = CMSampleBufferGetNumSamples(sb)
        let canais = max(1, Int(asbd.mChannelsPerFrame))
        let taxa = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48000
        let t0 = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
        guard n > 0, t0.isFinite else { return sb }
        let t1 = t0 + Double(n) / taxa
        guard ganhos.contains(where: { $0.fim > t0 && $0.inicio < t1 }) else { envelope = 1; return sb }
        let bytes = n * canais * (virgula ? 4 : 2)
        guard CMBlockBufferGetDataLength(bloco) >= bytes else { return sb }
        var dados = [UInt8](repeating: 0, count: bytes)
        let r = dados.withUnsafeMutableBytes { p in
            CMBlockBufferCopyDataBytes(bloco, atOffset: 0, dataLength: bytes, destination: p.baseAddress!)
        }
        guard r == kCMBlockBufferNoErr else { return sb }
        dados.withUnsafeMutableBytes { crus in
            if virgula {
                let d = crus.bindMemory(to: Float.self)
                processar(t0: t0, taxa: taxa, quadros: n, canais: canais,
                          ler: { i, c in d[i * canais + c] }, gravar: { i, c, v in d[i * canais + c] = v })
            } else {
                let d = crus.bindMemory(to: Int16.self)
                processar(t0: t0, taxa: taxa, quadros: n, canais: canais,
                          ler: { i, c in Float(d[i * canais + c]) / 32768 },
                          gravar: { i, c, v in d[i * canais + c] = Int16(clamping: Int((v * 32768).rounded())) })
            }
        }
        var novoBloco: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &novoBloco) == kCMBlockBufferNoErr,
              let nb = novoBloco else { return sb }
        let rr = dados.withUnsafeBytes { p in
            CMBlockBufferReplaceDataBytes(with: p.baseAddress!, blockBuffer: nb, offsetIntoDestination: 0, dataLength: bytes)
        }
        guard rr == kCMBlockBufferNoErr else { return sb }
        var novo: CMSampleBuffer?
        let st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: nb, formatDescription: fd, sampleCount: n,
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sb), packetDescriptions: nil,
            sampleBufferOut: &novo)
        return st == noErr ? (novo ?? sb) : sb
    }

    // MARK: prévia

    /// Estado do "tap" da prévia (formato que o player entrega).
    private final class CaixaTap {
        let proc: ProcessadorGanho
        var taxa: Double = 44100
        var canais = 2
        var planar = true
        var flutuante = true
        init(_ p: ProcessadorGanho) { proc = p }
    }

    /// Prévia: o som do player passa por este mesmo processador (o mixer do AVFoundation não aceita
    /// volume acima de 100%). nil se o iOS não criar o tap.
    func mixPrevia(trilha: AVAssetTrack) -> AVMutableAudioMix? {
        let caixa = CaixaTap(self)
        let info = Unmanaged.passRetained(caixa).toOpaque()
        var cb = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: info,
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<CaixaTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, formato in
                let c = Unmanaged<CaixaTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let f = formato.pointee
                c.taxa = f.mSampleRate > 0 ? f.mSampleRate : 44100
                c.canais = max(1, Int(f.mChannelsPerFrame))
                c.planar = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
                c.flutuante = f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
                c.proc.reiniciar()
            },
            unprepare: { _ in },
            process: { tap, quadros, _, lista, quadrosSaida, flagsSaida in
                var faixa = CMTimeRange()
                guard MTAudioProcessingTapGetSourceAudio(tap, quadros, lista, flagsSaida, &faixa, quadrosSaida) == noErr
                else { return }
                let c = Unmanaged<CaixaTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let t0 = CMTimeGetSeconds(faixa.start)
                let n = Int(quadrosSaida.pointee)
                guard c.flutuante, t0.isFinite, n > 0 else { return }
                let abl = UnsafeMutableAudioBufferListPointer(lista)
                if c.planar {
                    let ps = abl.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
                    guard !ps.isEmpty else { return }
                    c.proc.processar(t0: t0, taxa: c.taxa, quadros: n, canais: ps.count,
                                     ler: { i, k in ps[k][i] }, gravar: { i, k, v in ps[k][i] = v })
                } else {
                    guard let p = abl.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
                    let k0 = c.canais
                    c.proc.processar(t0: t0, taxa: c.taxa, quadros: n, canais: k0,
                                     ler: { i, k in p[i * k0 + k] }, gravar: { i, k, v in p[i * k0 + k] = v })
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else {
            Unmanaged<CaixaTap>.fromOpaque(info).release()
            return nil
        }
        let p = AVMutableAudioMixInputParameters(track: trilha)
        p.audioTapProcessor = tap
        let m = AVMutableAudioMix()
        m.inputParameters = [p]
        return m
    }
}

// MARK: - gravação

enum ConversorEdicao {
    /// Grava a edição em `pasta`. Devolve os arquivos gerados. O modo diz o que sai (um arquivo, um por trecho, só o som); as
    /// opções, como: vídeo, GIF ou WebP animado, com o tamanho, a cor e o enquadramento do conversor.
    static func gravar(fontes: [URL], projeto: ProjetoEdicao, opcoes o: OpcoesConversao, modo: ModoGravacaoEdicao,
                       pasta: URL, base: String, progresso: @escaping ConversorVideo.Progresso,
                       refazendo: (@Sendable (Bool) -> Void)? = nil) async throws -> [URL] {
        try FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        let trechos = projeto.trechos.filter { $0.duracaoOrigem > 0.01 }
        guard !trechos.isEmpty else { throw ErroApp("A edição está vazia.") }
        let cancel = Cancelamento()
        return try await withTaskCancellationHandler {
            switch modo {
            case .semRecodificar:
                guard trechos.count == 1, let t = trechos.first else {
                    throw ErroApp("Sem regravar só vale para um trecho de um vídeo só.")
                }
                let info = try await InfoMidia.ler(fontes[t.fonte])
                var oc = o
                oc.acao = .semRecodificar; oc.inicio = t.inicio; oc.fim = t.fim
                return [try await ConversorVideo.cortarSemRecodificar(fontes[t.fonte], info: info, o: oc, pasta: pasta,
                                                                      base: base, progresso: progresso)]
            case .audio:
                return [try await gravarAudio(fontes: fontes, trechos: trechos, o: o, pasta: pasta, base: base,
                                              cancel: cancel, progresso: progresso)]
            case .video:
                return [try await gravarImagem(fontes: fontes, trechos: trechos, o: o, pasta: pasta, base: base,
                                               cancel: cancel, progresso: progresso, refazendo: refazendo)]
            case .separados:
                var saida: [URL] = []
                let lista = ProjetoEdicao.posicionados(trechos)
                let primeiro = try await MontagemEdicao.tamanhoExibicao(AVURLAsset(url: fontes[lista[0].fonte]))
                for (k, t0) in lista.enumerated() {
                    try Task.checkCancellation()
                    var t = t0
                    t.posicao = 0                      // cada arquivo começa no próprio trecho
                    // o enquadramento foi desenhado sobre o primeiro vídeo: o de outro formato leva o dele
                    var oc = o
                    if let e = o.enquadramento, let de = primeiro,
                       let para = try await MontagemEdicao.tamanhoExibicao(AVURLAsset(url: fontes[t.fonte])) {
                        oc.enquadramento = e.adaptado(de: (Double(de.width), Double(de.height)), para: (Double(para.width), Double(para.height)))
                    }
                    let nome = base + "-" + String(format: "%02d", k + 1)
                    let n = Double(lista.count)
                    saida.append(try await gravarImagem(fontes: fontes, trechos: [t], o: oc, pasta: pasta, base: nome, cancel: cancel,
                                                        progresso: { p in progresso((Double(k) + p) / n) }, refazendo: refazendo))
                }
                return saida
            }
        } onCancel: { cancel.cancelar() }
    }

    /// O que a conversão precisa saber da edição: o formato é o do primeiro vídeo; a duração e o som, os da linha do tempo.
    static func info(fontes: [URL], trechos: [TrechoEdicao]) async throws -> InfoMidia {
        let lista = ProjetoEdicao.posicionados(trechos).filter { $0.duracaoOrigem > 0.01 && fontes.indices.contains($0.fonte) }
        guard let primeiro = lista.first else { throw ErroApp("A edição está vazia.") }
        var lidas: [Int: InfoMidia] = [:]
        func ler(_ k: Int) async throws -> InfoMidia {
            if let i = lidas[k] { return i }
            let i = try await InfoMidia.ler(fontes[k])
            lidas[k] = i
            return i
        }
        var info = try await ler(primeiro.fonte)
        info.duracao = ProjetoEdicao(fontes: [], trechos: lista).duracao
        info.tamanhoBytes = 0
        info.temAudio = false
        info.audioAAC = false                          // o som da edição é sempre refeito: não há o que copiar
        info.canais = 1
        for t in lista where t.volume > 0.001 {
            let i = try await ler(t.fonte)
            guard i.temAudio else { continue }
            if !info.temAudio { info.taxaAudio = i.taxaAudio }
            info.temAudio = true
            info.canais = max(info.canais, min(2, i.canais))
        }
        return info
    }

    /// As opções que valem numa edição: o corte e a velocidade são os da linha do tempo.
    private static func daEdicao(_ o: OpcoesConversao) -> OpcoesConversao {
        var oc = o
        oc.inicio = nil; oc.fim = nil; oc.velocidade = 1; oc.legenda = nil
        if !oc.animado { oc.acao = .video }
        return oc
    }

    /// Formato, cor e fps do resultado.
    static func plano(fontes: [URL], trechos: [TrechoEdicao], o oc: OpcoesConversao) async throws
        -> (info: InfoMidia, w: Int, h: Int, hdr: Bool, cor: [String: String], fps: Double) {
        let info = try await Self.info(fontes: fontes, trechos: trechos)
        guard info.temVideo else { throw ErroApp("O primeiro trecho não tem vídeo.") }
        let (w, h) = PlanoConversao.dimensoesSaida(info, oc)
        let hdr = PlanoConversao.hdrSaida(info, oc)
        return (info, w, h, hdr, ConversorVideo.coresDeSaida(info, hdr: hdr),
                oc.animado ? Double(max(1, oc.fpsAnimado)) : PlanoConversao.fpsSaida(info, oc))
    }

    /// Vídeo, GIF ou WebP animado, conforme as opções.
    private static func gravarImagem(fontes: [URL], trechos: [TrechoEdicao], o: OpcoesConversao, pasta: URL, base: String,
                                     cancel: Cancelamento, progresso: @escaping ConversorVideo.Progresso,
                                     refazendo: (@Sendable (Bool) -> Void)?) async throws -> URL {
        let oc = daEdicao(o)
        let p = try await plano(fontes: fontes, trechos: trechos, o: oc)
        let maisRapido = trechos.map { $0.velocidade }.max() ?? 1
        let fpsFonte = (p.info.fps > 1 ? p.info.fps : 30) * max(1, maisRapido)
        let m = try await MontagemEdicao.montar(fontes: fontes, trechos: trechos, tela: CGSize(width: p.w, height: p.h),
                                                fps: p.fps, cor: p.cor, fpsGrade: min(480, fpsFonte * 2),
                                                enquadramento: oc.enquadramento,
                                                quadro: CGSize(width: max(p.info.largura, 2), height: max(p.info.altura, 2)))
        guard let cv = m.video, let vcomp = m.videoComposition else { throw ErroApp("A edição não tem vídeo.") }
        let fundo = m.areas.isEmpty ? nil : FundoDesfocado(m.areas) { cancel.cancelar() }
        /// Se o fundo desfocado falhou, a gravação foi parada por ele: o erro é esse, não um cancelamento.
        func conferindo(_ grava: () async throws -> URL) async throws -> URL {
            do { return try await grava() } catch {
                if let f = fundo?.falha { throw ErroApp("Não consegui fazer o fundo desfocado: \(f)") }
                throw error
            }
        }
        if oc.animado {
            return try await conferindo {
                try await gravarAnimado(m, cv, vcomp, p.w, p.h, oc, fundo, pasta: pasta, base: base, cancel: cancel, progresso: progresso)
            }
        }
        var info = p.info
        info.temAudio = m.audio != nil
        return try await LimiteTamanho.gravar(oc, taxa: PlanoConversao.taxaVideo(info, oc), refazendo: refazendo) { taxa in
            try await conferindo {
                try await gravarVideo(m, cv, vcomp, p, oc, taxa: taxa, fundo, fonte: fontes[ProjetoEdicao.posicionados(trechos)[0].fonte],
                                      pasta: pasta, base: base, cancel: cancel, progresso: progresso)
            }
        }
    }

    private static func gravarVideo(_ m: MontagemEdicao, _ cv: AVAssetTrack, _ vcomp: AVVideoComposition,
                                    _ p: (info: InfoMidia, w: Int, h: Int, hdr: Bool, cor: [String: String], fps: Double),
                                    _ oc: OpcoesConversao, taxa: Double, _ fundo: FundoDesfocado?, fonte: URL, pasta: URL, base: String,
                                    cancel: Cancelamento, progresso: @escaping ConversorVideo.Progresso) async throws -> URL {
        let reader = try AVAssetReader(asset: m.composicao)
        let formatoPixel = p.hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: [cv],
                                                       videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: formatoPixel])
        vOut.videoComposition = vcomp
        vOut.alwaysCopiesSampleData = false
        guard reader.canAdd(vOut) else { throw ErroApp("O iPhone não conseguiu ler a edição.") }
        reader.add(vOut)

        let destino = Nuvem.semColisao(pasta.appendingPathComponent("\(base).mp4"))
        let writer = try AVAssetWriter(outputURL: destino, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let primeiro = AVURLAsset(url: fonte)
        writer.metadata = await ConversorVideo.metadadosSaida(primeiro, o: oc)
        var ambiente: Data?
        if p.hdr, let v0 = try await primeiro.loadTracks(withMediaType: .video).first,
           let fd = try await v0.load(.formatDescriptions).first {
            ambiente = CMFormatDescriptionGetExtension(fd, extensionKey: ConversorVideo.chaveAmbiente as CFString) as? Data
        }
        let vIn = AVAssetWriterInput(mediaType: .video,
                                     outputSettings: try ConversorVideo.ajustesVideo(writer, o: oc, info: p.info, w: p.w, h: p.h,
                                                                                    fps: p.fps, taxa: taxa, hdr: p.hdr,
                                                                                    cor: p.cor, ambiente: ambiente))
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)

        var pares: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(vOut as AVAssetReaderOutput, vIn)]
        if let ca = m.audio {
            let aOut = AVAssetReaderAudioMixOutput(audioTracks: [ca], audioSettings: ExtratorAudio.pcm(taxa: 48000, canais: 2, float: false))
            aOut.audioTimePitchAlgorithm = .spectral          // velocidade sem mudar o tom
            aOut.alwaysCopiesSampleData = false               // o volume entra nas amostras (ver `ganhos`)
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 48000, AVEncoderBitRateKey: oc.audioKbps * 1000])
            aIn.expectsMediaDataInRealTime = false
            if reader.canAdd(aOut), writer.canAdd(aIn) {
                reader.add(aOut); writer.add(aIn); pares.append((aOut, aIn))
            }
        }
        var ajustes: [Int: @Sendable (CMSampleBuffer) -> CMSampleBuffer] = [:]
        if !m.ganhos.isEmpty && pares.count > 1 {
            let proc = ProcessadorGanho(m.ganhos)
            ajustes[1] = { proc.aplicar(em: $0) }
        }
        var aoLer: (@Sendable (CMSampleBuffer) -> CMSampleBuffer)?
        if let fundo { aoLer = { fundo.aplicar(em: $0) } }
        try await Bombeador.bombear(reader: reader, writer: writer, pares: pares, inicio: .zero, duracao: m.duracao,
                                    cancel: cancel, progresso: progresso, quadro: ConversorVideo.duracaoDoQuadro(p.fps),
                                    ajustes: ajustes, aoLer: aoLer)
        return destino
    }

    private static func gravarAnimado(_ m: MontagemEdicao, _ cv: AVAssetTrack, _ vcomp: AVVideoComposition, _ w: Int, _ h: Int,
                                      _ oc: OpcoesConversao, _ fundo: FundoDesfocado?, pasta: URL, base: String,
                                      cancel: Cancelamento, progresso: @escaping ConversorVideo.Progresso) async throws -> URL {
        let reader = try AVAssetReader(asset: m.composicao)
        let saida = AVAssetReaderVideoCompositionOutput(videoTracks: [cv],
                                                        videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        saida.videoComposition = vcomp
        saida.alwaysCopiesSampleData = false
        guard reader.canAdd(saida) else { throw ErroApp("O iPhone não conseguiu ler a edição.") }
        reader.add(saida)
        var aoLer: (@Sendable (CMSampleBuffer) -> CMSampleBuffer)?
        if let fundo { aoLer = { fundo.aplicar(em: $0) } }
        return try await Animacao.codificar(reader, saida, w: w, h: h, inicio: .zero, total: m.duracao, o: oc, pasta: pasta, base: base,
                                            cancel: cancel, progresso: progresso, aoLer: aoLer)
    }

    /// Só o som da edição: M4A, MP3, OGG ou WAV.
    static func gravarAudio(fontes: [URL], trechos: [TrechoEdicao], o: OpcoesConversao, pasta: URL, base: String,
                            cancel: Cancelamento, progresso: @escaping ConversorVideo.Progresso) async throws -> URL {
        let info = try await Self.info(fontes: fontes, trechos: trechos)
        let m = try await MontagemEdicao.montar(fontes: fontes, trechos: trechos, tela: CGSize(width: 16, height: 16),
                                                fps: 30, cor: nil)
        guard let ca = m.audio else { throw ErroApp("Esses trechos não têm áudio.") }
        let formato = o.formatoAudio
        let comCodificador = formato == .mp3 || formato == .ogg         // LAME e Vorbis, compilados no app
        let canais = formato == .m4a ? 2 : info.canais
        let taxa: Double
        switch formato {
        case .m4a: taxa = 48000
        case .wav: taxa = o.wavTaxa > 0 ? Double(o.wavTaxa) : (info.taxaAudio > 0 ? info.taxaAudio : 48000)
        case .mp3, .ogg: taxa = info.taxaAudio == 44100 ? 44100 : 48000
        }
        let pcm = ExtratorAudio.pcm(taxa: taxa, canais: canais, float: comCodificador)
        let reader = try AVAssetReader(asset: m.composicao)
        let aOut = AVAssetReaderAudioMixOutput(audioTracks: [ca], audioSettings: pcm)
        aOut.audioTimePitchAlgorithm = .spectral
        aOut.alwaysCopiesSampleData = false
        guard reader.canAdd(aOut) else { throw ErroApp("Não consegui ler o áudio da edição.") }
        reader.add(aOut)
        var volume: (@Sendable (CMSampleBuffer) -> CMSampleBuffer)?
        if !m.ganhos.isEmpty {
            let proc = ProcessadorGanho(m.ganhos)
            volume = { proc.aplicar(em: $0) }
        }
        let destino = Nuvem.semColisao(pasta.appendingPathComponent("\(base).\(formato.rawValue)"))
        if comCodificador {
            try await ExtratorAudio.codificar(reader, aOut, para: destino, taxa: Int(taxa), canais: canais, o: o, inicio: .zero,
                                              duracao: m.duracao, cancel: cancel, progresso: progresso, aoLer: volume)
            return destino
        }
        let writer = try AVAssetWriter(outputURL: destino, fileType: formato == .wav ? .wav : .m4a)
        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: formato == .wav ? pcm : [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: canais,
            AVSampleRateKey: 48000, AVEncoderBitRateKey: o.audioKbps * 1000])
        aIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(aIn) else { throw ErroApp("Não consegui preparar o áudio.") }
        writer.add(aIn)
        var ajustes: [Int: @Sendable (CMSampleBuffer) -> CMSampleBuffer] = [:]
        if let volume { ajustes[0] = volume }
        try await Bombeador.bombear(reader: reader, writer: writer, pares: [(aOut, aIn)], inicio: .zero, duracao: m.duracao,
                                    cancel: cancel, progresso: progresso, ajustes: ajustes)
        progresso(1)
        return destino
    }
}

// MARK: - miniaturas e onda do som (para a linha do tempo)

actor AmostrasEdicao {
    static let shared = AmostrasEdicao()
    private var geradores: [URL: AVAssetImageGenerator] = [:]
    private var imagens: [String: UIImage] = [:]
    private var ondas: [URL: [Float]] = [:]

    /// Quadro do vídeo no instante `t` (arredondado a 0,5 s, guardado em memória).
    func miniatura(_ url: URL, _ t: Double) async -> UIImage? {
        let tr = (t * 2).rounded() / 2
        let chave = url.path + "@" + String(tr)
        if let i = imagens[chave] { return i }
        let g: AVAssetImageGenerator
        if let x = geradores[url] { g = x } else {
            g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width: 160, height: 160)
            g.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            g.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
            geradores[url] = g
        }
        guard let r = try? await g.image(at: CMTime(seconds: tr, preferredTimescale: 600)) else { return nil }
        let img = UIImage(cgImage: r.image)
        if imagens.count > 600 { imagens.removeAll() }
        imagens[chave] = img
        return img
    }

    /// Volume do áudio em 20 pontos por segundo (0…1), para desenhar a onda.
    func onda(_ url: URL) async -> [Float] {
        if let o = ondas[url] { return o }
        var pontos: [Float] = []
        let asset = AVURLAsset(url: url)
        if let trilha = try? await asset.loadTracks(withMediaType: .audio).first,
           let leitor = try? AVAssetReader(asset: asset) {
            let ajustes: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000,
                                          AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                                          AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                                          AVLinearPCMIsBigEndianKey: false]
            let saida = AVAssetReaderTrackOutput(track: trilha, outputSettings: ajustes)
            leitor.add(saida)
            if leitor.startReading() {
                var soma: Float = 0
                var n = 0
                while let buf = saida.copyNextSampleBuffer() {
                    guard let bloco = CMSampleBufferGetDataBuffer(buf) else { continue }
                    let tam = CMBlockBufferGetDataLength(bloco) / 4 * 4
                    if tam < 4 { continue }
                    var parte = [Float](repeating: 0, count: tam / 4)
                    parte.withUnsafeMutableBytes { p in
                        _ = CMBlockBufferCopyDataBytes(bloco, atOffset: 0, dataLength: tam, destination: p.baseAddress!)
                    }
                    for v in parte {
                        soma += v * v; n += 1
                        if n == 400 { pontos.append(sqrt(soma / 400)); soma = 0; n = 0 }
                    }
                }
            }
        }
        let maximo = max(pontos.max() ?? 1, 0.0001)
        let norm = pontos.map { min(1, $0 / maximo) }
        ondas[url] = norm
        return norm
    }
}
