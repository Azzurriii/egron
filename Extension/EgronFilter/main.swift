import Foundation
import NetworkExtension

// Entry point of the Egron filter system extension. The system starts this process (as root) once the
// extension is activated and the content filter is enabled; it keeps running with the app closed.
autoreleasepool {
    NEProvider.startSystemExtensionMode()
    IPCServer.shared.start()
}
dispatchMain()
