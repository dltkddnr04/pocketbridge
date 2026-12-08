import Foundation

/// Describes how much of the device protocol is currently known.
public enum ProtocolSpecificationStatus: Sendable, Equatable {
    case unspecified
    case externallyConfigured
}

/// A raw packet boundary without claiming a vendor-specific packet layout.
///
/// The bytes are intentionally opaque. No header, length, checksum, command
/// identifier, or byte ordering is inferred by this type.
public struct ProtocolPacket: Sendable, Equatable {
    public let rawBytes: Data

    public init(rawBytes: Data) {
        self.rawBytes = rawBytes
    }
}

/// A protocol command whose identifier has not been supplied by a verified
/// protocol specification.
public enum ProtocolCommand: Sendable, Equatable {
    case unspecified
    case externallyDefined(name: String)
}

/// Constants are deliberately an explicit placeholder until verified protocol
/// documentation is available. This type contains no guessed DJI values.
public struct ProtocolConstants: Sendable, Equatable {
    public let status: ProtocolSpecificationStatus

    public init(status: ProtocolSpecificationStatus = .unspecified) {
        self.status = status
    }

    public static let unspecified = ProtocolConstants()
}

public enum ProtocolCodecError: Error, Sendable, Equatable {
    case unavailable(reason: String)
    case unsupported(reason: String)
    case invalidInput(reason: String)
}

extension ProtocolCodecError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .unavailable(reason):
            return "Protocol codec unavailable: \(reason)"
        case let .unsupported(reason):
            return "Protocol codec unsupported: \(reason)"
        case let .invalidInput(reason):
            return "Invalid protocol input: \(reason)"
        }
    }
}

/// The codec boundary used by higher layers. Implementations must not invent
/// a protocol layout in order to encode or decode a packet.
public protocol ProtocolCodec: Sendable {
    func decode(rawBytes: Data) throws -> ProtocolPacket
    func encode(packet: ProtocolPacket) throws -> Data
}

/// A framing-level codec that preserves raw bytes exactly. It is not a DJI
/// packet encoder or decoder.
public struct RawProtocolCodec: ProtocolCodec {
    public init() {}

    public func decode(rawBytes: Data) throws -> ProtocolPacket {
        ProtocolPacket(rawBytes: rawBytes)
    }

    public func encode(packet: ProtocolPacket) throws -> Data {
        packet.rawBytes
    }
}

/// Explicit placeholder used until verified protocol framing is available.
public struct UnconfiguredProtocolCodec: ProtocolCodec {
    public init() {}

    public func decode(rawBytes: Data) throws -> ProtocolPacket {
        throw ProtocolCodecError.unavailable(
            reason: "No verified protocol framing has been configured. Raw bytes were not interpreted."
        )
    }

    public func encode(packet: ProtocolPacket) throws -> Data {
        throw ProtocolCodecError.unavailable(
            reason: "No verified protocol command or packet layout has been configured."
        )
    }
}

/// Verified Pocket 3 BLE profile values.
///
/// Provenance: OpenPocketCine BLE handbook
/// (https://openpocketcine.app/docs/protocol/ble/), Pocket 3 reference
/// (https://openpocketcine.app/docs/protocol/pocket3/), and Osmosis's protocol
/// map (https://github.com/KonradIT/osmosis/blob/main/docs/01-protocol-map.md).
/// The values here are profile facts only; pairing credentials and network
/// credentials are never supplied by this type.
public enum Pocket3BLEProfile {
    public static let serviceUUIDString = "FFF0"
    public static let pairingNotificationCharacteristicUUIDString = "FFF4"
    public static let duMLWriteCharacteristicUUIDString = "FFF5"
    public static let notifyCharacteristicUUIDString = pairingNotificationCharacteristicUUIDString
    public static let writeCharacteristicUUIDString = duMLWriteCharacteristicUUIDString

    /// FFF3 is not the verified DUML write characteristic and must never be
    /// selected for DUML writes.
    public static let forbiddenDUMLWriteCharacteristicUUIDString = "FFF3"

    /// Company identifiers are represented as their numeric Bluetooth values.
    /// On CoreBluetooth, the raw manufacturer bytes put the little-endian
    /// company identifier in the first two bytes.
    public static let djiCompanyIdentifier: UInt16 = 0x08AA
    public static let xtraCompanyIdentifier: UInt16 = 0xF7AA
    public static let pocket3ModelBytes = Data([0x20, 0x00])

    public static let duMLVersion: UInt8 = 1
    public static let minimumFrameLength = 13
    public static let maximumFrameLength = 0x3FF

    public static let pairingTarget: UInt16 = 0x0702
    /// Pocket 4 replies reverse the sender/receiver bytes in the target field.
    /// Confirmed in a hardware 07/45 response correlated by message ID.
    public static let pairingResponseTarget: UInt16 = 0x0207
    public static let pairingFlags: UInt8 = 0x40
    public static let pairingCommandSet: UInt8 = 0x07
    public static let pairingCommandID: UInt8 = 0x45
    public static let pairingApprovalRequestCommandID: UInt8 = 0x46

}

/// Pairing parameters observed/referenced for Pocket 4-family BLE pairing.
/// The token value is specific to this profile and is not a global DJI default.
/// Source: OpenPocketCine BLE pairing reference, which documents the 07/45
/// PackString(identifier) + PackString("osmo") request and 07/46 response ACK:
/// https://openpocketcine.app/docs/protocol/ble/
public enum Pocket4PairingProfile {
    public static let pairingToken = "osmo"

    /// Builds only the documented approval response shape. `messageID` must be
    /// copied from the received 07/46 request, not from the earlier 07/45.
    public static func approvalAcknowledgement(messageID: UInt16) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: Pocket3BLEProfile.pairingTarget,
            messageID: messageID,
            flags: 0x80,
            cmdSet: Pocket3BLEProfile.pairingCommandSet,
            cmdID: Pocket3BLEProfile.pairingApprovalRequestCommandID,
            payload: Data([0x00])
        )
    }
}

/// A typed DUML packet carried by the verified Pocket 3 BLE framing.
public struct DUMLBLEPacket: Sendable, Equatable {
    public let target: UInt16
    /// Encoded big-endian on BLE. The latest macOS Pocket 3 reference and
    /// Osmosis use this order; the Python implementation at
    /// https://github.com/sniffingpickles/DJI-Wifi-Connect/blob/main/pocket3/ble.py
    /// differs.
    public let messageID: UInt16
    public let flags: UInt8
    public let cmdSet: UInt8
    public let cmdID: UInt8
    public let payload: Data

    public init(
        target: UInt16,
        messageID: UInt16,
        flags: UInt8,
        cmdSet: UInt8,
        cmdID: UInt8,
        payload: Data = Data()
    ) {
        self.target = target
        self.messageID = messageID
        self.flags = flags
        self.cmdSet = cmdSet
        self.cmdID = cmdID
        self.payload = payload
    }

    public var commandSet: UInt8 { cmdSet }
    public var commandID: UInt8 { cmdID }
    public var typeBytes: Data { Data([flags, cmdSet, cmdID]) }
}

/// Small Pocket station-mode Wi-Fi command surface, based on the public
/// OpenPocketCine Pocket 3/Pocket 4 Pro observations. Pocket 4 regular remains
/// an experimental, unverified adaptation.
public enum Pocket4StationWiFiProfile {
    public static let commandSet: UInt8 = 0x07
    public static let outgoingTarget: UInt16 = 0x0702
    public static let responseTarget: UInt16 = 0x0207
    public static let flags: UInt8 = 0x40
    public static let readRoleCommandID: UInt8 = 0x39
    public static let switchToStationCommandID: UInt8 = 0x48
    public static let joinStationCommandID: UInt8 = 0x47

    public static func readRole(messageID: UInt16) -> DUMLBLEPacket {
        packet(commandID: readRoleCommandID, messageID: messageID, payload: Data([0x00]))
    }

    public static func switchToStation(messageID: UInt16) -> DUMLBLEPacket {
        packet(commandID: switchToStationCommandID, messageID: messageID, payload: Data([0x01]))
    }

    public static func joinStation(
        ssid: String,
        password: String,
        messageID: UInt16
    ) throws -> DUMLBLEPacket {
        let payload = try PackString.encode(ssid) + PackString.encode(password)
        return packet(commandID: joinStationCommandID, messageID: messageID, payload: payload)
    }

    /// Classifies only a reply correlated by incoming target, command set,
    /// command ID, and message ID. Unrelated valid packets remain ignorable.
    public static func classifyRoleResponse(
        _ packet: DUMLBLEPacket,
        messageID: UInt16
    ) -> Pocket4StationWiFiResponse {
        guard isCorrelated(packet, commandID: readRoleCommandID, messageID: messageID) else {
            return .unrelated
        }
        switch packet.payload {
        case Data([0x00, 0x00]):
            return .accessPoint
        case Data([0x00, 0x01]):
            return .station
        default:
            return .malformed
        }
    }

    public static func classifySwitchResponse(
        _ packet: DUMLBLEPacket,
        messageID: UInt16
    ) -> Pocket4StationWiFiResponse {
        guard isCorrelated(packet, commandID: switchToStationCommandID, messageID: messageID) else {
            return .unrelated
        }
        return packet.payload == Data([0x00, 0x00]) ? .accepted : .rejected
    }

    public static func classifyJoinResponse(
        _ packet: DUMLBLEPacket,
        messageID: UInt16
    ) -> Pocket4StationWiFiResponse {
        guard isCorrelated(packet, commandID: joinStationCommandID, messageID: messageID) else {
            return .unrelated
        }
        return packet.payload == Data([0x00, 0x00]) || packet.payload == Data([0x00, 0x00, 0x00])
            ? .accepted
            : .rejected
    }

    private static func packet(
        commandID: UInt8,
        messageID: UInt16,
        payload: Data
    ) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: outgoingTarget,
            messageID: messageID,
            flags: flags,
            cmdSet: commandSet,
            cmdID: commandID,
            payload: payload
        )
    }

    private static func isCorrelated(
        _ packet: DUMLBLEPacket,
        commandID: UInt8,
        messageID: UInt16
    ) -> Bool {
        packet.target == responseTarget
            && packet.messageID == messageID
            && packet.cmdSet == commandSet
            && packet.cmdID == commandID
    }
}

public enum Pocket4StationWiFiResponse: Sendable, Equatable {
    case unrelated
    case accessPoint
    case station
    case accepted
    case rejected
    case malformed
}

/// Reflected checksum functions used by the BLE DUML framing.
public enum DUMLBLECRC {
    /// CRC-8 with reflected polynomial 0x8C and initial value 0x77.
    public static func crc8(
        _ bytes: Data,
        initial: UInt8 = 0x77
    ) -> UInt8 {
        var crc = initial
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 {
                if crc & 0x01 != 0 {
                    crc = (crc >> 1) ^ 0x8C
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    /// CRC-16 with reflected polynomial 0x8408 and initial value 0x3692.
    public static func crc16(
        _ bytes: Data,
        initial: UInt16 = 0x3692
    ) -> UInt16 {
        var crc = initial
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if crc & 0x0001 != 0 {
                    crc = (crc >> 1) ^ 0x8408
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }
}

/// Convenience names for callers that do not need the checksum namespace.
public func duMLBLECRC8(_ bytes: Data) -> UInt8 {
    DUMLBLECRC.crc8(bytes)
}

public func duMLBLECRC16(_ bytes: Data) -> UInt16 {
    DUMLBLECRC.crc16(bytes)
}

public enum PackStringError: Error, Sendable, Equatable {
    case emptyValue
    case tooLong(byteCount: Int, maximum: Int)
    case truncated
    case trailingBytes
}

extension PackStringError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyValue:
            return "PackString values must not be empty."
        case let .tooLong(byteCount, maximum):
            return "PackString is \(byteCount) UTF-8 bytes; maximum is \(maximum)."
        case .truncated:
            return "PackString data is truncated."
        case .trailingBytes:
            return "PackString data contains trailing bytes."
        }
    }
}

/// The verified PackString representation is a one-byte UTF-8 length followed
/// by the UTF-8 bytes. Empty values can be explicitly allowed for generic
/// protocol fields, but pairing inputs use the validating default.
public enum PackString {
    public static let maximumUTF8ByteCount = 255

    public static func validate(
        _ value: String,
        allowingEmpty: Bool = false
    ) throws {
        let bytes = Data(value.utf8)
        if !allowingEmpty && bytes.isEmpty {
            throw PackStringError.emptyValue
        }
        guard bytes.count <= maximumUTF8ByteCount else {
            throw PackStringError.tooLong(
                byteCount: bytes.count,
                maximum: maximumUTF8ByteCount
            )
        }
    }

    public static func encode(
        _ value: String,
        allowingEmpty: Bool = false
    ) throws -> Data {
        try validate(value, allowingEmpty: allowingEmpty)
        let bytes = Data(value.utf8)
        return Data([UInt8(bytes.count)]) + bytes
    }

    public static func decode(
        _ data: Data,
        allowingEmpty: Bool = false
    ) throws -> String {
        var offset = 0
        let value = try decode(
            from: data,
            offset: &offset,
            allowingEmpty: allowingEmpty
        )
        guard offset == data.count else {
            throw PackStringError.trailingBytes
        }
        return value
    }

    public static func decode(
        from data: Data,
        offset: inout Int,
        allowingEmpty: Bool = false
    ) throws -> String {
        guard offset >= 0, offset < data.count else {
            throw PackStringError.truncated
        }
        let byteCount = Int(data[offset])
        offset += 1
        guard data.count - offset >= byteCount else {
            throw PackStringError.truncated
        }
        if byteCount == 0 && !allowingEmpty {
            throw PackStringError.emptyValue
        }
        let valueData = data.subdata(in: offset..<(offset + byteCount))
        offset += byteCount
        guard let value = String(data: valueData, encoding: .utf8) else {
            throw PackStringError.truncated
        }
        return value
    }
}

public enum DUMLBLECodecError: Error, Sendable, Equatable {
    case invalidMagic
    case unsupportedVersion(UInt8)
    case invalidLength(Int)
    case lengthMismatch(expected: Int, actual: Int)
    case invalidCRC8(expected: UInt8, actual: UInt8)
    case invalidCRC16(expected: UInt16, actual: UInt16)
    case payloadTooLong(Int)
}

extension DUMLBLECodecError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidMagic:
            return "DUML BLE frame has an invalid start-of-frame byte."
        case let .unsupportedVersion(version):
            return "DUML BLE frame version \(version) is not supported."
        case let .invalidLength(length):
            return "DUML BLE frame length \(length) is outside the verified range."
        case let .lengthMismatch(expected, actual):
            return "DUML BLE frame length is \(actual); expected \(expected)."
        case let .invalidCRC8(expected, actual):
            return "DUML BLE header CRC8 is \(actual); expected \(expected)."
        case let .invalidCRC16(expected, actual):
            return "DUML BLE frame CRC16 is \(actual); expected \(expected)."
        case let .payloadTooLong(byteCount):
            return "DUML BLE payload is \(byteCount) bytes and cannot fit in a 10-bit frame."
        }
    }
}

/// Codec for the verified BLE DUML frame layout.
public struct DUMLBLECodec: ProtocolCodec, Sendable, Equatable {
    public let version: UInt8

    public init(version: UInt8 = Pocket3BLEProfile.duMLVersion) {
        self.version = version
    }

    public func decodePacket(rawBytes: Data) throws -> DUMLBLEPacket {
        guard rawBytes.count >= Pocket3BLEProfile.minimumFrameLength else {
            throw ProtocolCodecError.invalidInput(
                reason: "DUML BLE frame is shorter than the minimum frame length."
            )
        }
        guard rawBytes[rawBytes.startIndex] == 0x55 else {
            throw ProtocolCodecError.invalidInput(
                reason: DUMLBLECodecError.invalidMagic.localizedDescription
            )
        }

        let encodedLength = Int(rawBytes[rawBytes.startIndex + 1])
            | (Int(rawBytes[rawBytes.startIndex + 2] & 0x03) << 8)
        guard encodedLength >= Pocket3BLEProfile.minimumFrameLength,
              encodedLength <= Pocket3BLEProfile.maximumFrameLength else {
            throw ProtocolCodecError.invalidInput(
                reason: DUMLBLECodecError.invalidLength(encodedLength).localizedDescription
            )
        }
        guard rawBytes.count == encodedLength else {
            throw ProtocolCodecError.invalidInput(
                reason: DUMLBLECodecError.lengthMismatch(
                    expected: encodedLength,
                    actual: rawBytes.count
                ).localizedDescription
            )
        }

        let encodedVersion = rawBytes[rawBytes.startIndex + 2] >> 2
        guard encodedVersion == Pocket3BLEProfile.duMLVersion else {
            throw ProtocolCodecError.invalidInput(
                reason: DUMLBLECodecError.unsupportedVersion(encodedVersion).localizedDescription
            )
        }

        let header = rawBytes.prefix(3)
        let actualCRC8 = rawBytes[rawBytes.startIndex + 3]
        let expectedCRC8 = DUMLBLECRC.crc8(Data(header))
        guard actualCRC8 == expectedCRC8 else {
            throw ProtocolCodecError.invalidInput(
                reason: DUMLBLECodecError.invalidCRC8(
                    expected: expectedCRC8,
                    actual: actualCRC8
                ).localizedDescription
            )
        }

        let body = rawBytes.prefix(encodedLength - 2)
        let expectedCRC16 = DUMLBLECRC.crc16(Data(body))
        let actualCRC16 = UInt16(rawBytes[rawBytes.startIndex + encodedLength - 2])
            | (UInt16(rawBytes[rawBytes.startIndex + encodedLength - 1]) << 8)
        guard actualCRC16 == expectedCRC16 else {
            throw ProtocolCodecError.invalidInput(
                reason: DUMLBLECodecError.invalidCRC16(
                    expected: expectedCRC16,
                    actual: actualCRC16
                ).localizedDescription
            )
        }

        let target = UInt16(rawBytes[rawBytes.startIndex + 4])
            | (UInt16(rawBytes[rawBytes.startIndex + 5]) << 8)
        let messageID = (UInt16(rawBytes[rawBytes.startIndex + 6]) << 8)
            | UInt16(rawBytes[rawBytes.startIndex + 7])
        let payload = rawBytes.subdata(in: 11..<(encodedLength - 2))
        return DUMLBLEPacket(
            target: target,
            messageID: messageID,
            flags: rawBytes[rawBytes.startIndex + 8],
            cmdSet: rawBytes[rawBytes.startIndex + 9],
            cmdID: rawBytes[rawBytes.startIndex + 10],
            payload: payload
        )
    }

    public func encode(packet: DUMLBLEPacket) throws -> Data {
        guard version == Pocket3BLEProfile.duMLVersion else {
            throw ProtocolCodecError.invalidInput(
                reason: DUMLBLECodecError.unsupportedVersion(version).localizedDescription
            )
        }
        let encodedLength = Pocket3BLEProfile.minimumFrameLength + packet.payload.count
        guard encodedLength <= Pocket3BLEProfile.maximumFrameLength else {
            throw ProtocolCodecError.invalidInput(
                reason: DUMLBLECodecError.payloadTooLong(packet.payload.count).localizedDescription
            )
        }

        let lengthLow = UInt8(encodedLength & 0xFF)
        let lengthAndVersionHighBits = version << 2
            | UInt8((encodedLength >> 8) & 0x03)
        var frame = Data([
            0x55,
            lengthLow,
            lengthAndVersionHighBits,
            0x00,
            UInt8(packet.target & 0xFF),
            UInt8(packet.target >> 8),
            UInt8(packet.messageID >> 8),
            UInt8(packet.messageID & 0xFF),
            packet.flags,
            packet.cmdSet,
            packet.cmdID
        ])
        frame[3] = DUMLBLECRC.crc8(Data(frame.prefix(3)))
        frame.append(packet.payload)
        let crc16 = DUMLBLECRC.crc16(frame)
        frame.append(UInt8(crc16 & 0xFF))
        frame.append(UInt8(crc16 >> 8))
        return frame
    }

    public func decode(rawBytes: Data) throws -> ProtocolPacket {
        _ = try decodePacket(rawBytes: rawBytes)
        return ProtocolPacket(rawBytes: rawBytes)
    }

    public func encode(packet: ProtocolPacket) throws -> Data {
        _ = try decodePacket(rawBytes: packet.rawBytes)
        return packet.rawBytes
    }
}

/// Incremental DUML decoder for ordered BLE notification chunks. It keeps
/// incomplete frames between calls, accepts multiple frames in one chunk, and
/// discards bytes before the next SOF so reconnect/noise cannot permanently
/// desynchronise the stream.
public struct DUMLBLEStreamDecoder: Sendable, Equatable {
    private var buffer = Data()
    private let codec: DUMLBLECodec

    public init(codec: DUMLBLECodec = DUMLBLECodec()) {
        self.codec = codec
    }

    public var bufferedByteCount: Int { buffer.count }

    public mutating func append(_ bytes: Data) throws -> [DUMLBLEPacket] {
        buffer.append(bytes)
        var packets: [DUMLBLEPacket] = []

        while true {
            guard let sofIndex = buffer.firstIndex(of: 0x55) else {
                buffer.removeAll(keepingCapacity: true)
                break
            }
            if sofIndex > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<sofIndex)
            }
            guard buffer.count >= 4 else { break }

            let encodedLength = Int(buffer[buffer.startIndex + 1])
                | (Int(buffer[buffer.startIndex + 2] & 0x03) << 8)
            let encodedVersion = buffer[buffer.startIndex + 2] >> 2
            guard encodedLength >= Pocket3BLEProfile.minimumFrameLength,
                  encodedLength <= Pocket3BLEProfile.maximumFrameLength else {
                buffer.removeFirst()
                throw ProtocolCodecError.invalidInput(
                    reason: DUMLBLECodecError.invalidLength(encodedLength).localizedDescription
                )
            }
            guard encodedVersion == Pocket3BLEProfile.duMLVersion else {
                buffer.removeFirst()
                throw ProtocolCodecError.invalidInput(
                    reason: DUMLBLECodecError.unsupportedVersion(encodedVersion).localizedDescription
                )
            }
            guard buffer.count >= encodedLength else { break }

            let frame = Data(buffer.prefix(encodedLength))
            // Consume each complete frame exactly once. BLE chunks may contain
            // multiple frames, so the next loop starts at the next SOF.
            buffer.removeFirst(encodedLength)
            packets.append(try codec.decodePacket(rawBytes: frame))
        }

        return packets
    }

    public mutating func feed(_ bytes: Data) throws -> [DUMLBLEPacket] {
        try append(bytes)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }
}

/// UDP DUML datalink envelope, distinct from the BLE DUML frame codec above.
/// Layout and handshake values are based on the public OpenPocketCine
/// DUML-transport handbook and its cited Osmosis cross-checks:
/// https://openpocketcine.app/docs/protocol/duml-transport/
/// This encodes only the documented envelope; it does not imply that every
/// camera command payload is known or supported.
public enum DUMLDatalinkCodec {
    public enum PacketType: UInt8, Sendable {
        case handshake = 0x00
        case telemetry = 0x01
        case video = 0x02
        case ackedData = 0x03
        case windowAck = 0x04
        case command = 0x05
    }

    public struct Header: Sendable, Equatable {
        public let totalLength: Int
        public let sessionID: UInt16
        public let sequence: UInt16
        public let packetType: UInt8
    }

    public enum CodecError: Error, Sendable, Equatable {
        case invalidLength
        case invalidHeaderChecksum
        case sequenceMustBeEightAligned
        case payloadTooLarge
    }

    /// Parses and validates the 8-byte UDP datalink header. The leading
    /// 0x8000 marker, declared length, and XOR byte are all checked.
    public static func decodeHeader(from datagram: Data) throws -> Header {
        guard datagram.count >= 8 else { throw CodecError.invalidLength }
        let bytes = Array(datagram.prefix(8))
        let encodedLength = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        guard encodedLength & 0x8000 != 0 else { throw CodecError.invalidLength }
        let totalLength = Int(encodedLength & 0x3FFF)
        guard totalLength == datagram.count else { throw CodecError.invalidLength }
        guard bytes[0...6].reduce(UInt8(0), ^) == bytes[7] else {
            throw CodecError.invalidHeaderChecksum
        }
        return Header(
            totalLength: totalLength,
            sessionID: UInt16(bytes[2]) | (UInt16(bytes[3]) << 8),
            sequence: UInt16(bytes[4]) | (UInt16(bytes[5]) << 8),
            packetType: bytes[6]
        )
    }

    /// Builds the documented 40-byte session-open payload. `baseSequence` is
    /// fresh per session and eight-aligned, as required by the public capture
    /// notes; no arbitrary fixed sequence is supplied by this API.
    public static func handshakeDatagram(
        sessionID: UInt16,
        sequence: UInt16,
        baseSequence: UInt16
    ) throws -> Data {
        guard baseSequence & 0x0007 == 0 else {
            throw CodecError.sequenceMustBeEightAligned
        }
        var payload = Data([
            0x00, 0x00, 0x64, 0x00, 0x64, 0x00, 0xC0, 0x05, 0x14, 0x00,
            0x00, 0x64, 0x00, 0x00, 0x01, 0x90, 0x01, 0xC0, 0x05, 0x14,
            0x00, 0x00, 0x64, 0x00, 0x14, 0x00, 0x64, 0x00, 0xC0, 0x05,
            0x14, 0x00, 0x00, 0x64, 0x00, 0x01, 0x01, 0x04, 0x01, 0x02
        ])
        payload[0] = UInt8(baseSequence & 0xFF)
        payload[1] = UInt8(baseSequence >> 8)
        return try envelope(
            packetType: PacketType.handshake.rawValue,
            payload: payload,
            sessionID: sessionID,
            sequence: sequence
        )
    }

    /// Wraps an already CRC-validated DUML frame in the observed command
    /// routing header. `commandCounter` is owned by the session driver.
    public static func commandDatagram(
        dumlFrame: Data,
        sessionID: UInt16,
        sequence: UInt16,
        commandCounter: UInt8
    ) throws -> Data {
        let previousSequence = sequence &- 8
        var payload = Data()
        payload.appendLE(previousSequence)
        payload.appendLE(sequence)
        payload.append(contentsOf: [0, 0, 0, 0, commandCounter, 0x01, 0x00, 0x00])
        payload.append(dumlFrame)
        return try envelope(
            packetType: PacketType.command.rawValue,
            payload: payload,
            sessionID: sessionID,
            sequence: sequence
        )
    }

    /// Encodes the documented three-window 34-byte acknowledgement packet.
    /// pktType 0x04 uses a literal zero envelope sequence; its cursors live in
    /// the payload and it does not share the pktType 0x05 command sequence lane.
    public static func windowAckDatagram(
        sessionID: UInt16,
        videoSequence: UInt16,
        ackedDataSequence: UInt16,
        extraSequence: UInt16
    ) throws -> Data {
        var payload = Data()
        for value in [videoSequence, ackedDataSequence, extraSequence] {
            payload.appendLE(value)
            payload.appendLE(value)
            payload.append(contentsOf: [0, 0, 0, 0])
        }
        payload.append(contentsOf: [0, 0])
        return try envelope(
            packetType: PacketType.windowAck.rawValue,
            payload: payload,
            sessionID: sessionID,
            sequence: 0
        )
    }

    private static func envelope(
        packetType: UInt8,
        payload: Data,
        sessionID: UInt16,
        sequence: UInt16
    ) throws -> Data {
        let totalLength = 8 + payload.count
        guard totalLength <= 0x3FFF else { throw CodecError.payloadTooLarge }
        let length = UInt16(0x8000 | totalLength)
        var header = Data()
        header.appendLE(length)
        header.appendLE(sessionID)
        header.appendLE(sequence)
        header.append(packetType)
        header.append(header.reduce(UInt8(0), ^))
        header.append(payload)
        return header
    }
}

/// Observed Pocket-family UDP datalink startup and live-view commands.
/// Sources: OpenPocketCine's live-view, DUML transport, and command references.
/// These are protocol facts, not confirmation that regular Pocket 4 firmware
/// accepts the same commands; that still requires a hardware session.
public enum PocketLiveViewProfile {
    public static let statusSubscriptionKeys = [
        "camcap_mode_profile",
        "camcap_video_format",
        "camcap_fov",
        "camcap_iso",
        "camcap_shutter",
        "camcap_photo_storage_format",
        "camcap_color_mode",
        "cam_storage",
        "cam_status",
        "timecode_info",
        "cam_expo_param",
        "cam_video_param_v2",
        "cam_record_time",
        "cam_image_effect",
        "cam_lens_state",
        "cam_fov",
        "cam_audio_status_v2"
    ]
    public static let firstStatusSubscriptionID: UInt32 = 0x69DF

    public static func statusSubscription(messageID: UInt16, index: Int) -> DUMLBLEPacket? {
        guard statusSubscriptionKeys.indices.contains(index) else { return nil }
        let key = Data(statusSubscriptionKeys[index].utf8)
        let subscriptionID = firstStatusSubscriptionID + UInt32(index)
        var payload = Data([0x02, 0x02, 0x00, 0x00])
        payload.append(contentsOf: [
            UInt8(subscriptionID & 0xFF),
            UInt8((subscriptionID >> 8) & 0xFF),
            UInt8((subscriptionID >> 16) & 0xFF),
            UInt8((subscriptionID >> 24) & 0xFF)
        ])
        payload.append(contentsOf: [0x00, 0x00, 0x00])
        payload.appendLE(UInt16(key.count + 6))
        payload.appendLE(UInt16(key.count))
        payload.append(key)
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        return DUMLBLEPacket(
            target: 0x2802,
            messageID: messageID,
            flags: 0x40,
            cmdSet: 0x00,
            cmdID: 0x99,
            payload: payload
        )
    }

    public static func appDeviceInfoRegistration(messageID: UInt16) -> DUMLBLEPacket {
        var payload = Data(repeating: 0, count: 62)
        payload[1] = 0x41
        payload[2] = 0x50
        payload[3] = 0x50
        payload[41] = 0x02
        payload[50] = 0x02
        payload[51] = 0x08
        return DUMLBLEPacket(
            target: 0x0802,
            messageID: messageID,
            flags: 0x80,
            cmdSet: 0x00,
            cmdID: 0x81,
            payload: payload
        )
    }

    public static func appPresence(messageID: UInt16) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: 0x0801,
            messageID: messageID,
            flags: 0x40,
            cmdSet: 0x00,
            cmdID: 0x88,
            payload: Data([
                0x17, 0x00, 0x46, 0x23, 0x7C, 0x41, 0x50,
                0x50, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02
            ])
        )
    }

    public static func liveEntryHint(messageID: UInt16) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: 0x0802,
            messageID: messageID,
            flags: 0x40,
            cmdSet: 0x02,
            cmdID: 0x68,
            payload: Data([0x08])
        )
    }

    public static func enablePreview(messageID: UInt16) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: 0x0802,
            messageID: messageID,
            flags: 0x40,
            cmdSet: 0x09,
            cmdID: 0xA8,
            payload: Data([0x00, 0x04, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        )
    }
}

/// Experimental LAN camera-control packets based on OpenPocketCine's public
/// command catalog and Pocket 3 gimbal observations. These mappings are not
/// hardware-verified by PocketBridge on a regular Pocket 4.
public enum Pocket4LANControlProfile {
    public enum GimbalMode: Sendable, Equatable, Hashable {
        case follow
        case tiltLocked
        case fpv
    }

    public enum GimbalSpeed: Sendable, Equatable, Hashable {
        case fast
        case normal
        case slow
    }

    public enum VideoResolution: UInt8, Sendable, Equatable, Hashable {
        case p1080 = 0x0A
        case p4K = 0x10
    }

    public enum VideoFrameRate: UInt8, Sendable, Equatable, Hashable {
        case fps24 = 0x01
        case fps25 = 0x02
        case fps30 = 0x03
        case fps48 = 0x04
        case fps50 = 0x05
        case fps60 = 0x06
    }

    /// The 10-byte 0x04/0x01 notify payload: pan at 0, tilt at 4, and the
    /// documented 4-byte trailer at 6. Each normalized axis is clamped to ±1.
    public static func panTilt(
        pan: Double,
        tilt: Double,
        messageID: UInt16
    ) -> DUMLBLEPacket {
        var payload = Data()
        payload.appendLE(axisValue(pan))
        payload.append(contentsOf: [0x00, 0x00])
        payload.appendLE(axisValue(tilt))
        payload.append(contentsOf: [0x00, 0x80, 0x22, 0x00])
        return DUMLBLEPacket(
            target: 0x0402,
            messageID: messageID,
            flags: 0x00,
            cmdSet: 0x04,
            cmdID: 0x01,
            payload: payload
        )
    }

    public static func recenter(messageID: UInt16) -> DUMLBLEPacket {
        gimbalCommand(messageID: messageID, commandID: 0x4C, payload: Data([0xFE, 0x08]))
    }

    public static func gimbalMode(
        _ mode: GimbalMode,
        messageID: UInt16
    ) -> [DUMLBLEPacket] {
        switch mode {
        case .follow:
            return [
                gimbalCommand(messageID: messageID, commandID: 0x4C, payload: Data([0x02, 0x08])),
                gimbalParameter(messageID: messageID &+ 1, parameter: 0x04, value: 0x00)
            ]
        case .tiltLocked:
            return [
                gimbalCommand(messageID: messageID, commandID: 0x4C, payload: Data([0x02, 0x08])),
                gimbalParameter(messageID: messageID &+ 1, parameter: 0x04, value: 0x01)
            ]
        case .fpv:
            return [gimbalCommand(messageID: messageID, commandID: 0x4C, payload: Data([0x01, 0x08]))]
        }
    }

    public static func gimbalSpeed(
        _ speed: GimbalSpeed,
        messageID: UInt16
    ) -> DUMLBLEPacket {
        let value: UInt8
        switch speed {
        case .fast: value = 0x00
        case .normal: value = 0x01
        case .slow: value = 0x02
        }
        return gimbalParameter(messageID: messageID, parameter: 0x05, value: value)
    }

    public static func recording(start: Bool, messageID: UInt16) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: 0x0102,
            messageID: messageID,
            flags: 0x40,
            cmdSet: 0x02,
            cmdID: 0x02,
            payload: Data([start ? 0x01 : 0x00])
        )
    }

    public static func videoFormat(
        resolution: VideoResolution,
        frameRate: VideoFrameRate,
        messageID: UInt16
    ) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: 0x0102,
            messageID: messageID,
            flags: 0x40,
            cmdSet: 0x02,
            cmdID: 0x18,
            payload: Data([resolution.rawValue, frameRate.rawValue, 0x00, 0x00, 0x00])
        )
    }

    private static func gimbalCommand(
        messageID: UInt16,
        commandID: UInt8,
        payload: Data
    ) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: 0x0402,
            messageID: messageID,
            flags: 0x40,
            cmdSet: 0x04,
            cmdID: commandID,
            payload: payload
        )
    }

    private static func gimbalParameter(
        messageID: UInt16,
        parameter: UInt8,
        value: UInt8
    ) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: 0x0402,
            messageID: messageID,
            flags: 0x40,
            cmdSet: 0x04,
            cmdID: 0x50,
            payload: Data([0x00, parameter, 0x01, value])
        )
    }

    private static func axisValue(_ normalized: Double) -> UInt16 {
        let clamped = min(max(normalized, -1), 1)
        return UInt16(1024 + (clamped * 550).rounded())
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }
}

public enum Pocket3PairingCommandError: Error, Sendable, Equatable {
    case invalidIdentifier(reason: String)
    case invalidPairingToken(reason: String)
}

extension Pocket3PairingCommandError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .invalidIdentifier(reason):
            return "Invalid pairing identifier: \(reason)"
        case let .invalidPairingToken(reason):
            return "Invalid pairingToken: \(reason)"
        }
    }
}

/// Representation-only pairing command. The caller supplies both fields;
/// this type deliberately has no default pairingToken or automatic workflow.
public struct Pocket3PairingCommand: Sendable, Equatable {
    public let identifier: String
    public let pairingToken: String
    public let messageID: UInt16
    private let packedPayload: Data

    public init(
        identifier: String,
        pairingToken: String,
        messageID: UInt16
    ) throws {
        let identifierBytes: Data
        do {
            try PackString.validate(identifier)
            identifierBytes = try PackString.encode(identifier)
        } catch {
            throw Pocket3PairingCommandError.invalidIdentifier(
                reason: error.localizedDescription
            )
        }
        let pairingTokenBytes: Data
        do {
            try PackString.validate(pairingToken)
            pairingTokenBytes = try PackString.encode(pairingToken)
        } catch {
            throw Pocket3PairingCommandError.invalidPairingToken(
                reason: error.localizedDescription
            )
        }
        self.identifier = identifier
        self.pairingToken = pairingToken
        self.messageID = messageID
        self.packedPayload = identifierBytes + pairingTokenBytes
    }

    public var packet: DUMLBLEPacket {
        // Initialization validates both PackStrings, so this representation
        // cannot fail while constructing the typed command.
        DUMLBLEPacket(
            target: Pocket3BLEProfile.pairingTarget,
            messageID: messageID,
            flags: Pocket3BLEProfile.pairingFlags,
            cmdSet: Pocket3BLEProfile.pairingCommandSet,
            cmdID: Pocket3BLEProfile.pairingCommandID,
            payload: packedPayload
        )
    }

    public func makePacket() -> DUMLBLEPacket { packet }

    public func encoded(using codec: DUMLBLECodec = DUMLBLECodec()) throws -> Data {
        try codec.encode(packet: packet)
    }
}

public enum Pocket3PairingResponse: Sendable, Equatable {
    case alreadyPaired
    case approvalRequired
    case approvalRequest
    case unrecognized(payload: Data)
}

public enum Pocket3PairingResponseClassifier {
    public static func classify(_ packet: DUMLBLEPacket) -> Pocket3PairingResponse {
        guard packet.target == Pocket3BLEProfile.pairingResponseTarget,
              packet.cmdSet == Pocket3BLEProfile.pairingCommandSet else {
            return .unrecognized(payload: packet.payload)
        }
        if packet.cmdID == Pocket3BLEProfile.pairingApprovalRequestCommandID {
            return .approvalRequest
        }
        guard packet.cmdID == Pocket3BLEProfile.pairingCommandID else {
            return .unrecognized(payload: packet.payload)
        }
        if packet.payload == Data([0x00, 0x01]) {
            return .alreadyPaired
        }
        if packet.payload == Data([0x00, 0x02]) {
            return .approvalRequired
        }
        return .unrecognized(payload: packet.payload)
    }
}

public struct Pocket3AdvertisementEvidence: Sendable, Equatable {
    public let hasPocket3Service: Bool
    public let nameMatchesPocket3Pattern: Bool
    public let manufacturerDataPresent: Bool
    public let manufacturerCompanyIdentifier: UInt16?
    public let manufacturerModelBytes: Data?
    public let reason: String

    public init(
        hasPocket3Service: Bool,
        nameMatchesPocket3Pattern: Bool,
        manufacturerDataPresent: Bool,
        manufacturerCompanyIdentifier: UInt16?,
        manufacturerModelBytes: Data?,
        reason: String
    ) {
        self.hasPocket3Service = hasPocket3Service
        self.nameMatchesPocket3Pattern = nameMatchesPocket3Pattern
        self.manufacturerDataPresent = manufacturerDataPresent
        self.manufacturerCompanyIdentifier = manufacturerCompanyIdentifier
        self.manufacturerModelBytes = manufacturerModelBytes
        self.reason = reason
    }
}

public enum Pocket3AdvertisementClassification: Sendable, Equatable {
    case confirmed(evidence: Pocket3AdvertisementEvidence)
    case pocket3Candidate(evidence: Pocket3AdvertisementEvidence)
    case unknown(evidence: Pocket3AdvertisementEvidence)

    public var evidence: Pocket3AdvertisementEvidence {
        switch self {
        case let .confirmed(evidence), let .pocket3Candidate(evidence), let .unknown(evidence):
            return evidence
        }
    }
}

public struct Pocket3Advertisement: Sendable, Equatable {
    public let name: String?
    public let serviceUUIDStrings: [String]
    /// Raw CoreBluetooth manufacturer bytes, including the two-byte
    /// little-endian company identifier when present.
    public let manufacturerData: Data?

    public init(
        name: String?,
        serviceUUIDStrings: [String] = [],
        manufacturerData: Data? = nil
    ) {
        self.name = name
        self.serviceUUIDStrings = serviceUUIDStrings
        self.manufacturerData = manufacturerData
    }
}

/// Conservative advertisement classifier. Manufacturer evidence can confirm
/// Pocket 3; service plus a conservative name can only produce a candidate.
/// A name by itself is never confirmation.
public enum Pocket3AdvertisementClassifier {
    public static func classify(
        advertisement: Pocket3Advertisement
    ) -> Pocket3AdvertisementClassification {
        classify(
            name: advertisement.name,
            serviceUUIDStrings: advertisement.serviceUUIDStrings,
            manufacturerData: advertisement.manufacturerData
        )
    }

    public static func classify(
        name: String?,
        serviceUUIDStrings: [String] = [],
        manufacturerData: Data? = nil
    ) -> Pocket3AdvertisementClassification {
        let hasPocket3Service = serviceUUIDStrings.contains {
            normalizedUUID($0) == normalizedUUID(Pocket3BLEProfile.serviceUUIDString)
        }
        let nameMatches = matchesPocket3Name(name)
        let manufacturer = parseManufacturerData(manufacturerData)
        let isConfirmed = manufacturer.companyIdentifier.map {
            ($0 == Pocket3BLEProfile.djiCompanyIdentifier
                || $0 == Pocket3BLEProfile.xtraCompanyIdentifier)
                && manufacturer.modelBytes == Pocket3BLEProfile.pocket3ModelBytes
        } ?? false
        let evidence = Pocket3AdvertisementEvidence(
            hasPocket3Service: hasPocket3Service,
            nameMatchesPocket3Pattern: nameMatches,
            manufacturerDataPresent: manufacturerData != nil,
            manufacturerCompanyIdentifier: manufacturer.companyIdentifier,
            manufacturerModelBytes: manufacturer.modelBytes,
            reason: reason(
                isConfirmed: isConfirmed,
                hasPocket3Service: hasPocket3Service,
                nameMatches: nameMatches,
                manufacturerDataPresent: manufacturerData != nil
            )
        )
        if isConfirmed {
            return .confirmed(evidence: evidence)
        }
        if hasPocket3Service && nameMatches {
            return .pocket3Candidate(evidence: evidence)
        }
        return .unknown(evidence: evidence)
    }

    public static func classify(
        manufacturerData: Data?,
        serviceUUIDs: [String],
        name: String?
    ) -> Pocket3AdvertisementClassification {
        classify(
            name: name,
            serviceUUIDStrings: serviceUUIDs,
            manufacturerData: manufacturerData
        )
    }

    private static func normalizedUUID(_ value: String) -> String {
        let compact = value.replacingOccurrences(of: "-", with: "").lowercased()
        if compact.count >= 8, compact.hasPrefix("0000") {
            return String(compact.dropFirst(4).prefix(4))
        }
        return compact
    }

    private static func matchesPocket3Name(_ name: String?) -> Bool {
        guard let name else { return false }
        let normalized = name.lowercased()
        let patterns = [
            "dji pocket 3",
            "dji pocket3",
            "osmo pocket 3",
            "osmo pocket3",
            "pocket 3",
            "pocket3"
        ]
        return patterns.contains { pattern in
            guard let range = normalized.range(of: pattern) else { return false }
            let after = normalized[range.upperBound...]
            return after.first.map { !$0.isNumber } ?? true
        }
    }

    private static func parseManufacturerData(_ data: Data?) -> (
        companyIdentifier: UInt16?,
        modelBytes: Data?
    ) {
        guard let data, data.count >= 2 else {
            return (nil, nil)
        }
        let companyIdentifier = UInt16(data[data.startIndex])
            | (UInt16(data[data.startIndex + 1]) << 8)
        let modelBytes = data.count >= 4
            ? data.subdata(in: 2..<4)
            : nil
        return (companyIdentifier, modelBytes)
    }

    private static func reason(
        isConfirmed: Bool,
        hasPocket3Service: Bool,
        nameMatches: Bool,
        manufacturerDataPresent: Bool
    ) -> String {
        if isConfirmed {
            return "Pocket 3 model bytes matched a documented DJI/Xtra company identifier."
        }
        if hasPocket3Service && nameMatches {
            return "Pocket 3 service and conservative name pattern matched; manufacturer confirmation was unavailable."
        }
        if nameMatches && !hasPocket3Service {
            return "Name matched a Pocket 3 pattern without the verified BLE service."
        }
        if manufacturerDataPresent {
            return "Manufacturer data was present but did not provide confirmed Pocket 3 evidence."
        }
        return "No confirmed or candidate Pocket 3 advertisement evidence was observed."
    }
}
