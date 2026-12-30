#if os(iOS) || GOCO_STREAMING_TESTS
//
//  Created by Dimitrios Chatzieleftheriou on 20/03/2024.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation

struct MP4Atom: Equatable, CustomDebugStringConvertible {
    let type: Int
    let size: Int
    let offset: Int
    var data: Data?

    var isFreeSpaceAtom: Bool {
        type == Atoms.free || type == Atoms.skip || type == Atoms.wide
    }

    var debugDescription: String {
        "[Atom][size: \(size))][type: \(Atoms.integerToFourCC(type) ?? "")][offset: \(offset)]"
    }
}

struct Mp4OptimizeInfo: Equatable {
    let moovOffset: Int
    let moovSize: Int
}

/// These are some atoms, helpful for audio mp4
enum Atoms {
    static var ftyp: Int { fourCcToInt("ftyp") }
    static var moov: Int { fourCcToInt("moov") }
    static var mdat: Int { fourCcToInt("mdat") }
    static var free: Int { fourCcToInt("free") }
    static var skip: Int { fourCcToInt("skip") }
    static var wide: Int { fourCcToInt("wide") }

    static var cmov: Int { fourCcToInt("cmov") }
    static var stco: Int { fourCcToInt("stco") }
    static var co64: Int { fourCcToInt("co64") }

    static var atomPreampleSize: Int = 8

    static func fourCcToInt(_ fourCc: String) -> Int {
        let data = fourCc.data(using: .ascii)!
        return Int(bigEndian: Int(data: data))
    }

    static func integerToFourCC(_ value: Int) -> String? {
        guard value >= 0, value <= 0xFFFF_FFFF else {
            return nil // Integer value out of range
        }

        var bytes: [UInt8] = []
        bytes.append(UInt8((value >> 24) & 0xFF))
        bytes.append(UInt8((value >> 16) & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
        bytes.append(UInt8(value & 0xFF))

        let data = Data(bytes)
        return String(data: data, encoding: .ascii)
    }
}

enum Mp4RestructureError: Error {
    case unableToRestructureData
    case missingMoovData
    case invalidMoovAtom
    case invalidAtomSize
    case invalidAtomType
    case invalidOffset
    case missingMdatAtom
    case missingMoovAtom
    case compressedAtomNotSupported
    case nonOptimizedMp4AndServerCannotSeek
    case networkError(Error)
}

final class Mp4Restructure {

    private var atomOffset: Int = 0
    private var atoms: [MP4Atom] = []
    private var ftyp: MP4Atom?
    private var foundMoov = false
    private var foundMdat = false

    private(set) var dataOptimized: Bool = false

    private var moovAtomSize: Int = 0

    func clear() {
        atomOffset = 0
        atoms = []
        ftyp = nil
        foundMdat = false
        foundMoov = false
    }

    /// Adjust the seekOffset of subtracting the moovAtomSize
    /// - Parameter offset: A byte offset
    /// - Returns: An adjusted byte offset
    func seekAdjusted(offset: Int) -> Int {
        offset - moovAtomSize
    }

    func restructureMoov(data: Data) throws -> (initialData: Data, mdatOffset: Int) {
        let (atomData, moovSize) = try doRestructureMoov(data: data)
        moovAtomSize = moovSize
        guard let mdatIndex = atoms.firstIndex(where: { $0.type == Atoms.mdat }) else {
            throw Mp4RestructureError.missingMdatAtom
        }
        let mdatAtom = atoms[mdatIndex]
        let atoms = Array(atoms[..<mdatIndex])
        let dataOfAtomsBefore = atoms.filter { $0.data != nil }.compactMap(\.data)
        let accumulatedInitialData = dataOfAtomsBefore.reduce(into: Data()) { partialResult, data in
            partialResult.append(data)
        }
        let initialData = accumulatedInitialData + atomData
        let mdatOffset: Int
        if let ftyp = ftyp {
            mdatOffset = ftyp.offset + ftyp.size
        } else {
            let freeSpaceAtoms = atoms.filter(\.isFreeSpaceAtom)
            let freeSpaceSize = freeSpaceAtoms.reduce(into: 0) { partialResult, atom in
                partialResult += atom.size
            }
            mdatOffset = mdatAtom.offset - freeSpaceSize
        }
        dataOptimized = true
        return (initialData, mdatOffset)
    }

    /// Returns `nil` if the data is optimized otherwise `Mp4OptimizeInfo`
    func checkIsOptimized(data: Data) throws -> Mp4OptimizeInfo? {
        while atomOffset < data.count {
            var atomSize = Int(try getInteger(data: data, offset: atomOffset) as UInt32)
            let atomType = Int(try getInteger(data: data, offset: atomOffset + 4) as UInt32)
            if atomSize == 0 {
                // Atom extends to EOF; nothing further can be parsed in this scan.
                break
            } else if atomSize == 1 {
                let extendedSize = try getInteger(data: data, offset: atomOffset + 8) as UInt64
                guard extendedSize >= 16, extendedSize <= UInt64(Int.max) else {
                    throw Mp4RestructureError.invalidAtomSize
                }
                atomSize = Int(extendedSize)
            } else if atomSize < 8 {
                throw Mp4RestructureError.invalidAtomSize
            }
            let (atomEnd, overflow) = atomOffset.addingReportingOverflow(atomSize)
            guard !overflow else {
                throw Mp4RestructureError.invalidAtomSize
            }
            switch atomType {
            case Atoms.ftyp:
                guard atomEnd <= data.count else {
                    throw Mp4RestructureError.invalidAtomSize
                }
                let ftypSlice = data[data.startIndex + atomOffset ..< data.startIndex + atomEnd]
                let ftyp = MP4Atom(type: atomType, size: atomSize, offset: atomOffset, data: Data(ftypSlice))
                self.ftyp = ftyp
                atoms.append(ftyp)
            case Atoms.mdat:
                let mdat = MP4Atom(type: atomType, size: atomSize, offset: atomOffset)
                atoms.append(mdat)
                foundMdat = true
            case Atoms.moov:
                let moov = MP4Atom(type: atomType, size: atomSize, offset: atomOffset)
                atoms.append(moov)
                foundMoov = true
            default:
                let atom = MP4Atom(type: atomType, size: atomSize, offset: atomOffset)
                atoms.append(atom)
            }
            if ftyp != nil {
                if foundMoov && !foundMdat {
                    StreamingLogger.debug("🕵️ detected an optimized mp4", category: .generic)
                    return nil
                } else if !foundMoov && foundMdat {
                    StreamingLogger.debug("🕵️ detected an non-optimized mp4", category: .generic)
                    return Mp4OptimizeInfo(moovOffset: atomEnd, moovSize: 0)
                }
            }
            atomOffset = atomEnd
        }
        return nil
    }

    /// logic taken from qt-faststart.c over at ffmpeg
    /// https://github.com/FFmpeg/FFmpeg/blob/b47b2c5b912558b639c8542993e1256f9c69e675/tools/qt-faststart.c
    private func doRestructureMoov(data: Data) throws -> (Data, Int) {
        var moovAtomSize: Int = 0
        var moovAtomType: Int = 0
        var originalData = ByteBuffer(data: data)
        var offset: Int = 0
        // do search for moov within the new data
        while offset < originalData.length {
            originalData.offset = offset
            guard originalData.bytesAvailable >= 8 else {
                throw Mp4RestructureError.missingMoovAtom
            }
            moovAtomSize = Int(try originalData.getInteger() as UInt32)
            moovAtomType = Int(try originalData.getInteger() as UInt32)
            if moovAtomSize == 1 {
                guard originalData.bytesAvailable >= 8 else {
                    throw Mp4RestructureError.invalidAtomSize
                }
                let extendedSize = try originalData.getInteger() as UInt64
                guard extendedSize >= 16, extendedSize <= UInt64(Int.max) else {
                    throw Mp4RestructureError.invalidAtomSize
                }
                moovAtomSize = Int(extendedSize)
            } else if moovAtomSize == 0 {
                moovAtomSize = originalData.length - offset
            } else if moovAtomSize < 8 {
                throw Mp4RestructureError.invalidAtomSize
            }

            if moovAtomType == Atoms.moov {
                break
            }
            let (nextOffset, overflow) = offset.addingReportingOverflow(moovAtomSize)
            guard !overflow, nextOffset > offset else {
                throw Mp4RestructureError.invalidAtomSize
            }
            offset = nextOffset
            originalData.offset = offset
        }

        // error if we couldn't find an moov type
        guard moovAtomType == Atoms.moov else {
            throw Mp4RestructureError.missingMoovAtom
        }
        guard moovAtomSize >= 8, offset <= originalData.length - moovAtomSize else {
            throw Mp4RestructureError.invalidMoovAtom
        }

        originalData.offset = offset
        var moovAtom = ByteBuffer(size: moovAtomSize)
        let slicedData: Data = try originalData.readBytes(moovAtom.length)
        moovAtom.writeBytes(slicedData)
        moovAtom.rewind()

        if moovAtom.length >= 16, try Int(moovAtom.getInteger(12) as UInt32) == Atoms.cmov {
            StreamingLogger.debug("Compressed moov atom not supported", category: .generic)
            throw Mp4RestructureError.compressedAtomNotSupported
        }

        var atomType: Int
        var atomSize: Int

        // crawl through the atom and restructure offsets
        while moovAtom.bytesAvailable >= 8 {
            let atomHead = moovAtom.offset
            atomType = try Int(moovAtom.getInteger(atomHead + 4) as UInt32)

            if !(atomType == Atoms.stco || atomType == Atoms.co64) {
                moovAtom.offset += 1
                continue
            }

            atomSize = try Int(moovAtom.getInteger(atomHead) as UInt32)
            if atomSize < 16 || atomSize > moovAtom.bytesAvailable {
                StreamingLogger.debug("aborting due to a bad size on an atom", category: .generic)
                throw Mp4RestructureError.unableToRestructureData
            }
            // we need to skip the offset by `12` which come from the bytes of [size/4][type/4][version/1][flags/3]
            // more info https://developer.apple.com/documentation/quicktime-file-format/chunk_offset_atom
            moovAtom.offset = atomHead + 12
            if moovAtom.bytesAvailable < 4 {
                StreamingLogger.debug("aborting due to a malformed atom", category: .generic)
                throw Mp4RestructureError.unableToRestructureData
            }

            // the next integer determines the `Number of entries`
            // https://developer.apple.com/documentation/quicktime-file-format/chunk_offset_atom/number_of_entries
            let numberOfOffsetEntries = try Int(moovAtom.getInteger() as UInt32)
            if atomType == Atoms.stco {
                StreamingLogger.debug("🏗️ patching stco atom...", category: .generic)
                guard numberOfOffsetEntries >= 0,
                      moovAtom.bytesAvailable / 4 >= numberOfOffsetEntries,
                      let moovSize32 = UInt32(exactly: moovAtomSize)
                else {
                    StreamingLogger.debug("aborting due to bad atom..", category: .generic)
                    throw Mp4RestructureError.unableToRestructureData
                }

                for _ in 0 ..< numberOfOffsetEntries {
                    let currentOffset = try moovAtom.getInteger(moovAtom.offset) as UInt32
                    let (adjustedOffset, addOverflow) = currentOffset.addingReportingOverflow(moovSize32)
                    guard !addOverflow else {
                        throw Mp4RestructureError.unableToRestructureData
                    }
                    moovAtom.put(adjustedOffset.bigEndian)
                }
            } else if atomType == Atoms.co64 {
                StreamingLogger.debug("🏗️ patching co64 atom...", category: .generic)
                guard numberOfOffsetEntries >= 0,
                      moovAtom.bytesAvailable / 8 >= numberOfOffsetEntries
                else {
                    StreamingLogger.debug("aborting due to bad atom..", category: .generic)
                    throw Mp4RestructureError.unableToRestructureData
                }
                for _ in 0 ..< numberOfOffsetEntries {
                    let currentOffset = try moovAtom.getInteger(moovAtom.offset) as UInt64
                    let (adjustedOffset, addOverflow) = currentOffset.addingReportingOverflow(UInt64(moovAtomSize))
                    guard !addOverflow else {
                        throw Mp4RestructureError.unableToRestructureData
                    }
                    moovAtom.put(adjustedOffset.bigEndian)
                }
            }
        }
        return (moovAtom.storage, moovAtomSize)
    }

    func getInteger<T: FixedWidthInteger>(data: Data, offset: Int) throws -> T {
        let sizeOfInteger = MemoryLayout<T>.size
        guard offset >= 0, offset <= data.count - sizeOfInteger else {
            throw ByteBuffer.Error.eof
        }
        let start = data.startIndex + offset
        let end = start + sizeOfInteger
        return T(data: data[start ..< end]).bigEndian
    }
}
#endif
