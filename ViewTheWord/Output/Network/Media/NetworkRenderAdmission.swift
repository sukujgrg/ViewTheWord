import Foundation

/// Builds and validates the immutable scripture render state before a helper
/// is asked to publish it.
nonisolated enum NetworkRenderAdmission {
    static func request(generation: UUID, content: NetworkScriptureContent, profile: NativeOutputProfile,
                        transparent: Bool, standbyClock: Bool) -> NetworkTextRenderRequest {
        NetworkTextRenderRequest(generation: generation, revision: 0, contentEpoch: 0, content: content, profile: profile,
                                 transparent: transparent, standbyClock: standbyClock)
    }

    static func problem(content: NetworkScriptureContent, profile: NativeOutputProfile) -> String? {
        let request = request(generation: UUID(), content: content, profile: profile, transparent: true, standbyClock: false)
        guard request.isValid else {
            return "The verse exceeds network output limits: 32,768 UTF-8 text bytes total and 8,192 bytes per field."
        }
        do {
            let packet = NetworkHelperPacket(kind: .render, generation: request.generation, request: request)
            guard try NetworkHelperWire.encode(packet).count <= NetworkHelperWire.maximumMessageBytes else {
                return "The verse exceeds the 65,536-byte network render packet limit after text encoding."
            }
        } catch {
            return "The verse could not be encoded for network output. Check its appearance and text before presenting."
        }
        return nil
    }
}
