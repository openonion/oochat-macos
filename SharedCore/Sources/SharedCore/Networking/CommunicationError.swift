import Foundation

public enum CommunicationError: Error, Sendable, Equatable {
    case invalidEndpoint
    case invalidHTTPResponse
    case httpStatus(Int, body: Data)
    case notConnected
    case receiveAlreadyInProgress
    case connectionChanged
    case unsupportedMessage
}
