import Foundation

/// How phones reach a presentation: the local server (the default) or the internet relay
/// (only when chosen). Both feed the same panel, device list, disconnect button and commands.
@MainActor protocol RemoteLink: AnyObject {
    var running: Bool { get }
    /// Devices a phone is using now; the presenter window counts these.
    var connectedDevices: [RemoteServer.Device] { get }
    /// Devices the panel lists, each with a 끊기 button.
    var listedDevices: [RemoteServer.Device] { get }
    /// The next-slide JPEG and the slide it shows.
    var thumbnail: (index: Int, jpeg: Data)? { get set }
    /// The largest JPEG this link can carry, or nil for no limit.
    var thumbnailLimit: Int? { get }
    var onCommand: ((RemoteProtocol.Command) -> Void)? { get set }
    var onChange: (() -> Void)? { get set }
    var onFail: ((String?) -> Void)? { get set }
    func broadcast(_ state: RemoteState)
    /// Revoke a device; it has to scan a new QR code to come back.
    func disconnect(key: String)
    /// Turn the link off. `ended`: the presentation ended, rather than only the remote.
    func stop(ended: Bool)
}

extension RemoteLink {
    func stop() { stop(ended: true) }
}

extension RemoteServer: RemoteLink {
    var listedDevices: [Device] { connectedDevices }
    var thumbnailLimit: Int? { nil }
}
