import Foundation
import NetworkExtension

// The system starts this process as root once the extension is activated and the content filter is enabled.
autoreleasepool {
    NEProvider.startSystemExtensionMode()
    IPCServer.shared.start()
}
dispatchMain()
