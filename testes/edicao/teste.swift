import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UIKit
import VideoToolbox

// Grava edições de verdade com o código do app (Edicao.swift, FundoDesfocado.swift, ConversorVideo.swift, Animacao.swift e
// ExtratorAudio.swift, sem mudar uma linha), num Mac, e confere o que saiu. Uso: teste <pasta de trabalho>

struct Cor: CustomStringConvertible {
    var r: Double, g: Double, b: Double
    var description: String { "(\(Int(r)),\(Int(g)),\(Int(b)))" }
    func perto(_ o: Cor, _ t: Double) -> Bool { abs(r - o.r) <= t && abs(g - o.g) <= t && abs(b - o.b) <= t }
    var claro: Double { max(r, g, b) }
    static let vermelho = Cor(r: 220, g: 30, b: 30), verde = Cor(r: 30, g: 200, b: 30), azul = Cor(r: 30, g: 30, b: 220), amarelo = Cor(r: 220, g: 220, b: 30)
    static let ciano = Cor(r: 30, g: 200, b: 200), roxo = Cor(r: 200, g: 30, b: 200)
}

/// O resultado aparece na página da execução, sem precisar abrir o log.
func anotar(_ titulo: String, _ texto: String, erro: Bool = false) {
    let t = texto.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "\n", with: "%0A")
    print("::\(erro ? "error" : "notice") title=\(titulo)::\(t)")
}

@MainActor final class Placar {
    var certos = 0, notas: [String] = [], erros: [String] = []
    func confere(_ ok: Bool, _ oque: String) { if ok { certos += 1 } else { erros.append(oque); print("ERRO: \(oque)") } }
}

// MARK: - vídeos de teste

/// Um vídeo de quatro cores (em cima à esquerda, em cima à direita, embaixo à esquerda, embaixo à direita), com um quadrado
/// branco andando no meio e um tom de 440 Hz. ruido: pontos ao acaso, para o codificador sofrer.
func criar(_ u: URL, _ w: Int, _ h: Int, segundos: Double, fps: Int = 30, _ cores: [Cor], ruido: Bool = false) async throws {
    let escritor = try AVAssetWriter(outputURL: u, fileType: .mp4)
    let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000]])
    let quadros = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
    let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48000, AVEncoderBitRateKey: 192_000])
    escritor.add(v); escritor.add(a)
    guard escritor.startWriting() else { throw ErroApp("não consegui criar o vídeo de teste: \(escritor.error?.localizedDescription ?? "?")") }
    escritor.startSession(atSourceTime: .zero)
    // som e imagem vão juntos: com uma trilha muito na frente da outra, o AVAssetWriter para de aceitar a da frente
    func esperar(_ i: AVAssetWriterInput) async throws {
        while !i.isReadyForMoreMediaData {
            guard escritor.status == .writing else { throw ErroApp("o vídeo de teste parou: \(escritor.error?.localizedDescription ?? "?")") }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
    var fd: CMAudioFormatDescription?
    var asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                           mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
    var k = 0
    /// O tom, em blocos de 1024 amostras, até o instante s.
    func som(ate s: Double) async throws {
        while Double(k) < s * 48000 {
            try await esperar(a)
            var pcm = [Int16](repeating: 0, count: 2048)
            for i in 0..<1024 {
                let fase: Double = 2 * Double.pi * 440 * Double(k + i) / 48000
                pcm[i * 2] = Int16(sin(fase) * 16000); pcm[i * 2 + 1] = pcm[i * 2]
            }
            var bloco: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 4096, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: 4096, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bloco)
            _ = pcm.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bloco!, offsetIntoDestination: 0, dataLength: 4096) }
            var sb: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bloco!, formatDescription: fd!, sampleCount: 1024,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(k), timescale: 48000), packetDescriptions: nil, sampleBufferOut: &sb)
            guard a.append(sb!) else { throw ErroApp("o som de teste parou: \(escritor.error?.localizedDescription ?? "?")") }
            k += 1024
        }
    }
    let total = Int(segundos * Double(fps))
    var acaso: UInt64 = 88_172_645_463_325_252
    for n in 0..<total {
        try await som(ate: Double(n + 1) / Double(fps))
        try await esperar(v)
        var px: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, quadros.pixelBufferPool!, &px)
        guard let px else { throw ErroApp("sem memória para o quadro de teste") }
        CVPixelBufferLockBaseAddress(px, [])
        let p = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self), passo = CVPixelBufferGetBytesPerRow(px)
        let lado = min(w, h) / 10, qx = n * (w - lado) / max(1, total), qy = h / 2 - lado / 2
        for y in 0..<h {
            for x in 0..<w {
                let i = y * passo + x * 4
                if ruido {
                    acaso ^= acaso << 13; acaso ^= acaso >> 7; acaso ^= acaso << 17
                    p[i] = UInt8(acaso & 255); p[i + 1] = UInt8(acaso >> 8 & 255); p[i + 2] = UInt8(acaso >> 16 & 255); p[i + 3] = 255
                    continue
                }
                let c = x >= qx && x < qx + lado && y >= qy && y < qy + lado ? Cor(r: 235, g: 235, b: 235) : cores[(y * 2 / h) * 2 + x * 2 / w]
                p[i] = UInt8(c.b); p[i + 1] = UInt8(c.g); p[i + 2] = UInt8(c.r); p[i + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(px, [])
        guard quadros.append(px, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: CMTimeScale(fps))) else {
            throw ErroApp("o vídeo de teste parou no quadro \(n): \(escritor.error?.localizedDescription ?? "?")")
        }
    }
    v.markAsFinished()
    try await som(ate: segundos)
    a.markAsFinished()
    await escritor.finishWriting()
    guard escritor.status == .completed else { throw ErroApp("o vídeo de teste não fechou: \(escritor.error?.localizedDescription ?? "?")") }
}

/// O quadro de um vídeo no instante t, como números.
struct Quadro {
    var w = 0, h = 0, px: [UInt8] = []
    init(_ img: CGImage) {
        w = img.width; h = img.height
        px = [UInt8](repeating: 0, count: w * h * 4)
        let (largura, altura) = (w, h)
        px.withUnsafeMutableBytes { b in
            let c = CGContext(data: b.baseAddress, width: largura, height: altura, bitsPerComponent: 8, bytesPerRow: largura * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            c?.draw(img, in: CGRect(x: 0, y: 0, width: largura, height: altura))
        }
    }
    static func de(_ u: URL, _ t: Double) async throws -> Quadro {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: u))
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60); g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
        return Quadro(try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image)
    }
    /// A cor média em volta de um ponto (0…1 da largura e da altura).
    func cor(_ fx: Double, _ fy: Double) -> Cor {
        let cx = min(w - 1, Int(fx * Double(w))), cy = min(h - 1, Int(fy * Double(h)))
        var s = (0.0, 0.0, 0.0), n = 0.0
        for y in max(0, cy - 3)...min(h - 1, cy + 3) { for x in max(0, cx - 3)...min(w - 1, cx + 3) {
            let i = (y * w + x) * 4
            s.0 += Double(px[i]); s.1 += Double(px[i + 1]); s.2 += Double(px[i + 2]); n += 1
        } }
        return Cor(r: s.0 / n, g: s.1 / n, b: s.2 / n)
    }
}

// MARK: - o fundo desfocado, direto nos três formatos de quadro

@MainActor func testarFundo(_ p: Placar) {
    let w = 360, h = 640, area = CGRect(x: 0, y: 220, width: 360, height: 200)
    let formatos: [(OSType, String, Int)] = [(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, "SDR 8 bits", 1),
                                             (kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, "HDR 10 bits", 2), (kCVPixelFormatType_32BGRA, "BGRA", 4)]
    for (formato, nome, bytes) in formatos {
        var px: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, formato, [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](), kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &px)
        guard let px else { p.confere(false, "\(nome): não criei o quadro"); continue }
        let hdr = formato == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        CVBufferSetAttachment(px, kCVImageBufferYCbCrMatrixKey, hdr ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(px, kCVImageBufferColorPrimariesKey, hdr ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(px, kCVImageBufferTransferFunctionKey, hdr ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        // cinza claro com um degradê, barras pretas
        CVPixelBufferLockBaseAddress(px, [])
        func brilho(_ x: Int, _ y: Int) -> Int { Int(area.minY)..<Int(area.maxY) ~= y ? 120 + x * 80 / w : 16 }
        if bytes == 4 {
            let b = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self), passo = CVPixelBufferGetBytesPerRow(px)
            for y in 0..<h { for x in 0..<w { let v = brilho(x, y); for c in 0..<3 { b[y * passo + x * 4 + c] = UInt8(v == 16 ? 0 : v) }; b[y * passo + x * 4 + 3] = 255 } }
        } else {
            for plano in 0..<2 {
                let b = CVPixelBufferGetBaseAddressOfPlane(px, plano)!, passo = CVPixelBufferGetBytesPerRowOfPlane(px, plano)
                for y in 0..<(h >> plano) { for x in 0..<w {
                    let v = plano == 0 ? brilho(x, y) : 128
                    if bytes == 1 { b.storeBytes(of: UInt8(v), toByteOffset: y * passo + x, as: UInt8.self) }
                    else { b.storeBytes(of: UInt16(v * 4) << 6, toByteOffset: y * passo + x * 2, as: UInt16.self) }
                } }
            }
        }
        CVPixelBufferUnlockBaseAddress(px, [])
        var fd: CMVideoFormatDescription?, sb: CMSampleBuffer?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: px, formatDescriptionOut: &fd)
        var t = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(value: 1, timescale: 1), decodeTimeStamp: .invalid)
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: px, formatDescription: fd!, sampleTiming: &t, sampleBufferOut: &sb)
        let fundo = FundoDesfocado([AreaDoTrecho(inicio: .zero, fim: CMTime(value: 2, timescale: 1), area: area)]) {}
        let novo = fundo.aplicar(em: sb!)
        if let f = fundo.falha { p.confere(false, "\(nome): \(f)"); continue }
        guard let q = CMSampleBufferGetImageBuffer(novo) else { p.confere(false, "\(nome): sem quadro"); continue }
        p.confere(CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(novo), CMTime(value: 1, timescale: 1)) == 0, "\(nome): mudou o tempo do quadro")
        p.confere(CVPixelBufferGetPixelFormatType(q) == formato, "\(nome): mudou o formato")
        CVPixelBufferLockBaseAddress(px, .readOnly); CVPixelBufferLockBaseAddress(q, .readOnly)
        func linha(_ b: CVPixelBuffer, _ plano: Int, _ y: Int) -> [UInt8] {
            let base = bytes == 4 ? CVPixelBufferGetBaseAddress(b)! : CVPixelBufferGetBaseAddressOfPlane(b, plano)!
            let passo = bytes == 4 ? CVPixelBufferGetBytesPerRow(b) : CVPixelBufferGetBytesPerRowOfPlane(b, plano)
            return Array(UnsafeRawBufferPointer(start: base + y * passo, count: w * bytes))
        }
        var iguais = true
        for plano in 0..<(bytes == 4 ? 1 : 2) { for y in (Int(area.minY) >> plano)..<(Int(area.maxY) >> plano) where linha(px, plano, y) != linha(q, plano, y) { iguais = false } }
        p.confere(iguais, "\(nome): a parte do vídeo mudou")
        // as barras: 80% do cinza do vídeo (em 0…255, faixa de vídeo nos formatos 4:2:0), mais claro à direita
        func valor(_ x: Int, _ y: Int) -> Double {
            let l = linha(q, 0, y)
            switch bytes { case 1: return Double(l[x]); case 2: return Double((Int(l[x * 2 + 1]) << 8 | Int(l[x * 2])) >> 6) / 4; default: return Double(l[x * 4]) }
        }
        for y in [20, 120, h - 120, h - 20] {
            let (e, d) = (valor(40, y), valor(w - 40, y))
            let cinza = bytes == 4 ? 160 * 0.8 : 16 + (160 - 16) * 0.8
            p.confere(abs((e + d) / 2 - cinza) < 22 && d > e, "\(nome): barra errada na linha \(y): \(Int(e)) a \(Int(d)), esperava perto de \(Int(cinza))")
        }
        p.notas.append("\(nome): vídeo intacto, barras de \(Int(valor(40, 120))) a \(Int(valor(w - 40, 120)))")
        CVPixelBufferUnlockBaseAddress(px, .readOnly); CVPixelBufferUnlockBaseAddress(q, .readOnly)
    }
}

// MARK: - edições inteiras

@MainActor func testarEdicoes(_ p: Placar, _ pasta: URL) async throws {
    let a = pasta.appendingPathComponent("deitado.mp4"), b = pasta.appendingPathComponent("em pe.mp4"), r = pasta.appendingPathComponent("ruido.mp4")
    try await criar(a, 1280, 720, segundos: 3, [.vermelho, .verde, .azul, .amarelo])
    try await criar(b, 720, 1280, segundos: 2, [.ciano, .ciano, .roxo, .roxo])
    try await criar(r, 640, 360, segundos: 6, [], ruido: true)
    let fontes = [a, b, r]
    func trecho(_ k: Int, _ i: Double, _ f: Double, em pos: Double, volume: Double = 1) -> TrechoEdicao {
        TrechoEdicao(fonte: k, inicio: i, fim: f, volume: volume, posicao: pos)
    }
    let doisFormatos = [trecho(0, 0.5, 2.5, em: 0), trecho(1, 0, 2, em: 2)]
    var refeitas = 0
    func grava(_ nome: String, _ t: [TrechoEdicao], _ modo: ModoGravacaoEdicao = .video, _ mexer: (inout OpcoesConversao) -> Void) async throws -> [URL] {
        var o = OpcoesConversao(); o.ladoMenor = 0; o.qualidade = 0.75; o.codec = .h264
        mexer(&o)
        let contador = Contador()
        let u = try await ConversorEdicao.gravar(fontes: fontes, projeto: ProjetoEdicao(fontes: fontes.map(\.lastPathComponent), trechos: t), opcoes: o, modo: modo,
                                                 pasta: pasta.appendingPathComponent(nome, isDirectory: true), base: nome) { _ in } refazendo: { if $0 { contador.soma() } }
        refeitas = contador.n
        return u
    }
    func enquadrado(_ m: Enquadramento.Modo, _ prop: Double, _ rec: Recorte = Recorte()) -> Enquadramento { var e = Enquadramento(); e.modo = m; e.proporcao = prop; e.recorte = rec; return e }
    func confereTamanho(_ u: URL, _ w: Int, _ h: Int, _ s: Double, _ nome: String) async throws {
        let i = try await InfoMidia.ler(u)
        p.confere(i.largura == w && i.altura == h, "\(nome): saiu \(i.largura)×\(i.altura), esperava \(w)×\(h)")
        p.confere(abs(i.duracao - s) < 0.15, "\(nome): saiu com \(i.duracao) s, esperava \(s)")
        p.confere(i.temAudio, "\(nome): sem som")
    }
    let preto = Cor(r: 0, g: 0, b: 0), tol = 45.0

    // como sempre foi: o formato do primeiro, o outro com barras pretas
    var u = try await grava("normal", doisFormatos) { _ in }[0]
    try await confereTamanho(u, 1280, 720, 4, "normal")
    var q = try await Quadro.de(u, 1), q2 = try await Quadro.de(u, 3)
    p.confere(q.cor(0.2, 0.2).perto(.vermelho, tol) && q.cor(0.8, 0.8).perto(.amarelo, tol), "normal: cores \(q.cor(0.2, 0.2)) \(q.cor(0.8, 0.8))")
    p.confere(q2.cor(0.1, 0.5).perto(preto, 20) && q2.cor(0.5, 0.2).perto(.ciano, tol), "normal, 2º trecho: \(q2.cor(0.1, 0.5)) \(q2.cor(0.5, 0.2))")

    // preencher 9:16: o meio do deitado; o em pé inteiro, sem barras
    let meio = Recorte(x: 0.5 - 0.5 * 9 / 16 * 9 / 16, y: 0, largura: 9.0 / 16 * 9 / 16, altura: 1)
    u = try await grava("preencher", doisFormatos) { $0.enquadramento = enquadrado(.preencher, 9.0 / 16, meio) }[0]
    q = try await Quadro.de(u, 1); q2 = try await Quadro.de(u, 3)
    p.confere(abs(Double(q.w) / Double(q.h) - 9.0 / 16) < 0.01, "preencher: saiu \(q.w)×\(q.h)")
    p.confere(q.cor(0.2, 0.1).perto(.vermelho, tol) && q.cor(0.8, 0.1).perto(.verde, tol) && q.cor(0.2, 0.9).perto(.azul, tol), "preencher: \(q.cor(0.2, 0.1)) \(q.cor(0.8, 0.1)) \(q.cor(0.2, 0.9))")
    p.confere(q2.cor(0.03, 0.1).perto(.ciano, tol) && q2.cor(0.97, 0.9).perto(.roxo, tol), "preencher, 2º trecho: \(q2.cor(0.03, 0.1)) \(q2.cor(0.97, 0.9))")

    // caber e desfocado em 9:16: o vídeo no mesmo lugar, a diferença é só nas barras
    let caber = try await grava("caber", doisFormatos) { $0.enquadramento = enquadrado(.caber, 9.0 / 16) }[0]
    let desfocado = try await grava("desfocado", doisFormatos) { $0.enquadramento = enquadrado(.desfocar, 9.0 / 16) }[0]
    let c1 = try await Quadro.de(caber, 1), d1 = try await Quadro.de(desfocado, 1), d3 = try await Quadro.de(desfocado, 3)
    p.confere(c1.w == d1.w && c1.h == d1.h, "desfocado: saiu \(d1.w)×\(d1.h) e o caber \(c1.w)×\(c1.h)")
    p.confere(c1.cor(0.5, 0.1).perto(preto, 20) && c1.cor(0.5, 0.95).perto(preto, 20), "caber: barras \(c1.cor(0.5, 0.1))")
    for (x, y) in [(0.1, 0.4), (0.9, 0.4), (0.1, 0.62), (0.9, 0.62)] { p.confere(d1.cor(x, y).perto(c1.cor(x, y), 12), "desfocado: o vídeo mudou em \(x),\(y): \(c1.cor(x, y)) → \(d1.cor(x, y))") }
    let (bv, bg) = (d1.cor(0.15, 0.15), d1.cor(0.85, 0.15))
    p.confere(bv.r > 90 && bv.r > bv.g * 1.6 && bg.g > 90 && bg.g > bg.r * 1.6, "desfocado: barras \(bv) e \(bg), esperava vermelho e verde escuros")
    p.confere(bv.claro < 215 && bg.claro < 200, "desfocado: as barras não escureceram \(bv) \(bg)")
    p.confere(d3.cor(0.05, 0.05).perto(.ciano, tol) && d3.cor(0.95, 0.95).perto(.roxo, tol), "desfocado, trecho que cobre tudo: \(d3.cor(0.05, 0.05))")
    p.notas.append("Desfocado \(d1.w)×\(d1.h): barras \(bv) e \(bg)")

    // livre: o quarto de cima à esquerda
    u = try await grava("livre", [doisFormatos[0]]) { $0.enquadramento = enquadrado(.livre, 1, Recorte(x: 0, y: 0, largura: 0.5, altura: 0.5)) }[0]
    q = try await Quadro.de(u, 1)
    p.confere(q.w == 640 && q.h == 360 && q.cor(0.1, 0.1).perto(.vermelho, tol) && q.cor(0.9, 0.2).perto(.vermelho, tol), "livre: \(q.w)×\(q.h) \(q.cor(0.9, 0.2))")

    // espaço vazio com fundo desfocado: continua preto, e os trechos dos lados não
    u = try await grava("espaco", [trecho(0, 0, 1, em: 0), trecho(0, 1, 2, em: 2)]) { $0.enquadramento = enquadrado(.desfocar, 9.0 / 16) }[0]
    let (e0, e1, e2) = (try await Quadro.de(u, 0.5), try await Quadro.de(u, 1.5), try await Quadro.de(u, 2.5))
    p.confere(e1.cor(0.5, 0.5).claro < 20 && e1.cor(0.2, 0.1).claro < 20, "espaço: \(e1.cor(0.5, 0.5)) \(e1.cor(0.2, 0.1))")
    p.confere(e0.cor(0.15, 0.15).claro > 90 && e2.cor(0.15, 0.15).claro > 90, "ao lado do espaço: \(e0.cor(0.15, 0.15)) \(e2.cor(0.15, 0.15))")

    // cada trecho no seu formato
    let cada = try await grava("cada", doisFormatos, .separados) { _ in }
    p.confere(cada.count == 2, "cada trecho: \(cada.count) arquivos")
    if cada.count == 2 { try await confereTamanho(cada[0], 1280, 720, 2, "cada 1"); try await confereTamanho(cada[1], 720, 1280, 2, "cada 2") }

    // o limite, com ruído (o pior caso para o codificador)
    for (codec, nome) in [(OpcoesConversao.Codec.h264, "H.264"), (.hevc, "HEVC")] {
        do {
            var usadas = OpcoesConversao()
            let l = try await grava("limite \(nome)", [trecho(2, 0, 6, em: 0)]) { $0.codec = codec; $0.modoTaxa = .alvo; $0.alvoMB = 1.5; $0.audioKbps = 96; usadas = $0 }
            let deu = LimiteTamanho.tamanho(l[0]), nota = LimiteTamanho.nota([(l[0], usadas)])
            p.confere(deu <= 1_500_000 || nota != nil, "limite \(nome): passou (\(deu) bytes) e não avisou")
            p.confere(refeitas <= 2, "limite \(nome): gravou de novo \(refeitas) vezes")
            p.notas.append("Limite de 1,5 MB em \(nome): saiu com \(String(format: "%.2f", Double(deu) / 1e6)) MB, gravou de novo \(refeitas)×")
        } catch { p.notas.append("Limite em \(nome): este Mac não gravou (\(error.localizedDescription))") }
    }

    // GIF e WebP da edição, com o fundo desfocado
    u = try await grava("gif", doisFormatos) { $0.acao = .gif; $0.larguraAnimada = 320; $0.fpsAnimado = 10; $0.enquadramento = enquadrado(.desfocar, 9.0 / 16) }[0]
    if let f = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(f, 5, nil) {
        let g = Quadro(img), n = CGImageSourceGetCount(f)
        p.confere(abs(n - 40) <= 1, "GIF: \(n) quadros, esperava 40")
        p.confere(g.w == 320 && abs(g.h - 568) <= 2, "GIF: \(g.w)×\(g.h)")
        p.confere(g.cor(0.15, 0.15).r > 80 && g.cor(0.15, 0.4).perto(.vermelho, 60), "GIF: barras \(g.cor(0.15, 0.15)) vídeo \(g.cor(0.15, 0.4))")
    } else { p.confere(false, "GIF: não abriu") }
    _ = try await grava("webp", doisFormatos) { $0.acao = .webpAnimado; $0.larguraAnimada = 320; $0.fpsAnimado = 15 }
    p.confere(abs(Recebido.quadrosWebP - 60) <= 1, "WebP: \(Recebido.quadrosWebP) quadros, esperava 60")

    // só o som: o segundo trecho com metade do volume, nos dois caminhos (WAV e o dos codificadores em C)
    let comVolume = [trecho(0, 0, 2, em: 0), trecho(1, 0, 2, em: 2, volume: 0.5)]
    func forca(_ s: [Float], _ de: Int, _ ate: Int) -> Double { guard s.count >= ate, ate > de else { return -1 }; return sqrt(s[de..<ate].reduce(0) { $0 + Double($1 * $1) } / Double(ate - de)) }
    u = try await grava("som", comVolume, .audio) { $0.acao = .audio; $0.formatoAudio = .wav }[0]
    let arq = try AVAudioFile(forReading: u), buf = AVAudioPCMBuffer(pcmFormat: arq.processingFormat, frameCapacity: AVAudioFrameCount(arq.length))!
    try arq.read(into: buf)
    let wav = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
    let (f1, f2) = (forca(wav, 24_000, 72_000), forca(wav, 120_000, 168_000))
    p.confere(f1 > 0.2 && abs(f2 / f1 - 0.5) < 0.06, "WAV: volumes \(f1) e \(f2)")
    _ = try await grava("som mp3", comVolume, .audio) { $0.acao = .audio; $0.formatoAudio = .mp3 }
    let (m1, m2) = (forca(Recebido.som, 24_000, 72_000), forca(Recebido.som, 120_000, 168_000))
    p.confere(m1 > 0.2 && abs(m2 / m1 - 0.5) < 0.06, "MP3: volumes \(m1) e \(m2) em \(Recebido.som.count) amostras")
    u = try await grava("som m4a", comVolume, .audio) { $0.acao = .audio; $0.formatoAudio = .m4a; $0.audioKbps = 128 }[0]
    let im = try await InfoMidia.ler(u)
    p.confere(im.audioAAC && abs(im.duracao - 4) < 0.1, "M4A: \(im)")
}

final class Contador: @unchecked Sendable { private(set) var n = 0; func soma() { n += 1 } }

@main struct Teste {
    @MainActor static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)              // linha a linha: se cair no meio, o que já saiu não se perde
        let p = Placar()
        let pasta = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: pasta, withIntermediateDirectories: true)
        testarFundo(p)
        do { try await testarEdicoes(p, pasta) } catch { p.confere(false, "parou: \(error.localizedDescription) | \(error)") }
        anotar(p.erros.isEmpty ? "Gravar edição" : "Gravar edição: \(p.erros.count) problemas",
               (p.erros.isEmpty ? ["\(p.certos) conferências, tudo certo."] : ["\(p.certos) certas."] + p.erros.prefix(20)).joined(separator: "\n")
               + "\n" + p.notas.joined(separator: "\n"), erro: !p.erros.isEmpty)
        exit(p.erros.isEmpty ? 0 : 1)
    }
}
