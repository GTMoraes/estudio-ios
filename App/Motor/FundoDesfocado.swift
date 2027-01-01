import Foundation
import AVFoundation
import CoreImage
import CoreMedia

/// Onde um trecho da edição fica na tela do resultado (pixels, origem no canto de cima) e quando.
struct AreaDoTrecho: Equatable {
    var inicio: CMTime
    var fim: CMTime
    var area: CGRect
}

/// "Caber com fundo desfocado" na gravação da edição. A composição entrega cada quadro com o vídeo no lugar e barras pretas;
/// aqui as barras viram o próprio vídeo ampliado, desfocado e um pouco mais escuro. O vídeo em si é copiado byte a byte: nada
/// dele é recalculado. Serve para o vídeo (SDR de 8 bits e HDR de 10) e para o GIF e o WebP (BGRA).
final class FundoDesfocado: @unchecked Sendable {
    private let areas: [AreaDoTrecho]
    private let parar: @Sendable () -> Void
    // sem gestão de cor: as contas são nos valores do próprio vídeo, então o fundo sai no mesmo espaço de cor dele
    private let contexto = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    private var piscina: CVPixelBufferPool?
    /// Por que parou (nil = está tudo bem).
    private(set) var falha: String?

    /// parar: chamado se um quadro não puder ser feito (a gravação não continua com barras pretas sem avisar).
    init(_ areas: [AreaDoTrecho], parar: @escaping @Sendable () -> Void) {
        self.areas = areas
        self.parar = parar
    }

    func aplicar(em sb: CMSampleBuffer) -> CMSampleBuffer {
        guard falha == nil, let px = CMSampleBufferGetImageBuffer(sb) else { return sb }
        let t = CMSampleBufferGetPresentationTimeStamp(sb)
        // a mesma regra da composição: vale o último trecho que já começou; entre dois trechos a tela é preta
        guard let a = areas.last(where: { CMTimeCompare($0.inicio, t) <= 0 }), CMTimeCompare(t, a.fim) < 0 else { return sb }
        let tela = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px))
        guard a.area != tela else { return sb }                 // o vídeo cobre tudo
        do {
            return try autoreleasepool { try refazer(sb, px, a.area, tela) }
        } catch {
            falha = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            parar()
            return sb
        }
    }

    private func refazer(_ sb: CMSampleBuffer, _ px: CVPixelBuffer, _ area: CGRect, _ tela: CGRect) throws -> CMSampleBuffer {
        let novo = try quadroNovo(como: px)
        CVBufferPropagateAttachments(px, novo)                  // matriz e espaço de cor do vídeo
        // o Core Image conta as linhas de baixo para cima
        let video = CGRect(x: area.minX, y: tela.height - area.maxY, width: area.width, height: area.height)
        let r: CGFloat = 8                                      // desfoca em 1/8 do tamanho (leve)
        let s = max(tela.width / video.width, tela.height / video.height) / r
        let pequeno = CIImage(cvPixelBuffer: px, options: [.colorSpace: NSNull()])
            .cropped(to: video).clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -video.midX, y: -video.midY))
            .transformed(by: CGAffineTransform(scaleX: s, y: s))
            .applyingGaussianBlur(sigma: Double(max(tela.width, tela.height) / r) * 0.035)
        let fundo = pequeno
            .transformed(by: CGAffineTransform(scaleX: r, y: r))
            .transformed(by: CGAffineTransform(translationX: tela.midX, y: tela.midY))
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.32])      // 20% mais escuro
            .cropped(to: tela)
        let destino = CIRenderDestination(pixelBuffer: novo)
        destino.colorSpace = nil
        _ = try contexto.startTask(toRender: fundo, to: destino).waitUntilCompleted()
        try copiar(px, para: novo, area)
        return try amostra(novo, no: sb)
    }

    private func quadroNovo(como px: CVPixelBuffer) throws -> CVPixelBuffer {
        if piscina == nil {
            let a: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(px),
                kCVPixelBufferWidthKey as String: CVPixelBufferGetWidth(px),
                kCVPixelBufferHeightKey as String: CVPixelBufferGetHeight(px),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, a as CFDictionary, &piscina)
        }
        var b: CVPixelBuffer?
        if let piscina { CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, piscina, &b) }
        guard let b else { throw ErroApp("faltou memória para o quadro") }
        return b
    }

    /// A área do vídeo, linha por linha. `area` em pixels pares: nos formatos 4:2:0 a cor vem de dois em dois pixels.
    private func copiar(_ de: CVPixelBuffer, para: CVPixelBuffer, _ area: CGRect) throws {
        guard CVPixelBufferLockBaseAddress(de, .readOnly) == kCVReturnSuccess else { throw ErroApp("não consegui ler o quadro") }
        defer { CVPixelBufferUnlockBaseAddress(de, .readOnly) }
        guard CVPixelBufferLockBaseAddress(para, []) == kCVReturnSuccess else { throw ErroApp("não consegui gravar o quadro") }
        defer { CVPixelBufferUnlockBaseAddress(para, []) }
        let x = Int(area.minX), y = Int(area.minY), w = Int(area.width), h = Int(area.height)
        func linhas(_ a: UnsafeMutableRawPointer?, _ passoA: Int, _ b: UnsafeMutableRawPointer?, _ passoB: Int,
                    y: Int, h: Int, de inicio: Int, bytes: Int) throws {
            guard let a, let b, inicio + bytes <= min(passoA, passoB) else { throw ErroApp("quadro num formato inesperado") }
            for l in y..<(y + h) { memcpy(b + l * passoB + inicio, a + l * passoA + inicio, bytes) }
        }
        switch CVPixelBufferGetPixelFormatType(de) {
        case kCVPixelFormatType_32BGRA:
            try linhas(CVPixelBufferGetBaseAddress(de), CVPixelBufferGetBytesPerRow(de),
                       CVPixelBufferGetBaseAddress(para), CVPixelBufferGetBytesPerRow(para), y: y, h: h, de: x * 4, bytes: w * 4)
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            let n = CVPixelBufferGetPixelFormatType(de) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ? 2 : 1
            // brilho: um valor por pixel; cor: dois valores a cada 2 × 2 pixels (a mesma largura em bytes, metade das linhas)
            for plano in 0..<2 {
                try linhas(CVPixelBufferGetBaseAddressOfPlane(de, plano), CVPixelBufferGetBytesPerRowOfPlane(de, plano),
                           CVPixelBufferGetBaseAddressOfPlane(para, plano), CVPixelBufferGetBytesPerRowOfPlane(para, plano),
                           y: y / (plano + 1), h: h / (plano + 1), de: x * n, bytes: w * n)
            }
        default: throw ErroApp("quadro num formato inesperado")
        }
    }

    /// O quadro novo no lugar do antigo, com o mesmo tempo.
    private func amostra(_ px: CVPixelBuffer, no sb: CMSampleBuffer) throws -> CMSampleBuffer {
        var formato: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: px, formatDescriptionOut: &formato)
        var tempo = CMSampleTimingInfo()
        CMSampleBufferGetSampleTimingInfo(sb, at: 0, timingInfoOut: &tempo)
        var nova: CMSampleBuffer?
        if let formato {
            CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: px, formatDescription: formato,
                                                     sampleTiming: &tempo, sampleBufferOut: &nova)
        }
        guard let nova else { throw ErroApp("não consegui montar o quadro") }
        return nova
    }
}
