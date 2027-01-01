@_exported import CoreAudio            // no Mac Catalyst o AVFoundation não traz junto
import Foundation
import CoreImage

// O que o código do app usa e este teste não leva junto.

struct ErroApp: LocalizedError { let mensagem: String; init(_ m: String) { mensagem = m }; var errorDescription: String? { mensagem } }
struct ProjetoLegenda: Codable, Equatable {}
final class PintorLegenda: @unchecked Sendable { init(projeto: ProjetoLegenda, tela: CGSize) {}; func imagem(em t: Double) -> CIImage? { nil } }
struct Recorte: Codable, Equatable { var x = 0.0, y = 0.0, largura = 1.0, altura = 1.0 }
func formatarDuracao(_ s: Double?) -> String? { s.map { "\($0) s" } }
func os_proc_available_memory() -> Int { 3_000_000_000 }
enum Nuvem {
    static func semColisao(_ url: URL) -> URL {
        var u = url, n = 1
        while FileManager.default.fileExists(atPath: u.path) {
            u = url.deletingLastPathComponent().appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(n).\(url.pathExtension)"); n += 1
        }
        return u
    }
}

/// O que os codificadores em C (LAME, Vorbis e libwebp, compilados só para o iPhone) receberiam.
enum Recebido {
    nonisolated(unsafe) static var som: [Float] = []
    nonisolated(unsafe) static var quadrosWebP = 0
}
private let qualquer = OpaquePointer(bitPattern: 8)
func cod_mp3_abrir(_ c: UnsafePointer<CChar>!, _ taxa: Int32, _ canais: Int32, _ kbps: Int32) -> OpaquePointer! { Recebido.som = []; return qualquer }
func cod_mp3_escrever(_ c: OpaquePointer!, _ pcm: UnsafePointer<Float>!, _ n: Int32) -> Int32 { Recebido.som += UnsafeBufferPointer(start: pcm, count: Int(n)); return 0 }
func cod_mp3_fechar(_ c: OpaquePointer!) -> Int32 { 0 }
func cod_ogg_abrir(_ c: UnsafePointer<CChar>!, _ taxa: Int32, _ canais: Int32, _ q: Float) -> OpaquePointer! { Recebido.som = []; return qualquer }
func cod_ogg_escrever(_ c: OpaquePointer!, _ pcm: UnsafePointer<Float>!, _ n: Int32) -> Int32 { Recebido.som += UnsafeBufferPointer(start: pcm, count: Int(n)); return 0 }
func cod_ogg_fechar(_ c: OpaquePointer!) -> Int32 { 0 }
func cod_webpanim_abrir(_ w: Int32, _ h: Int32, _ q: Float, _ laco: Int32) -> OpaquePointer! { Recebido.quadrosWebP = 0; return qualquer }
func cod_webpanim_quadro(_ a: OpaquePointer!, _ p: UnsafePointer<UInt8>!, _ passo: Int32, _ ms: Int32) -> Int32 { Recebido.quadrosWebP += 1; return 0 }
func cod_webpanim_fechar(_ a: OpaquePointer!, _ ms: Int32, _ p: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>!, _ n: UnsafeMutablePointer<Int>!) -> Int32 {
    let b = UnsafeMutablePointer<UInt8>.allocate(capacity: 4); b.initialize(repeating: 1, count: 4); p.pointee = b; n.pointee = 4; return 0
}
func cod_webp_liberar(_ p: UnsafeMutablePointer<UInt8>!) { p.deallocate() }
