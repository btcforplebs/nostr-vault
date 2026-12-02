import Foundation

/// Rewrites a live stream's HLS master playlist for listening only
/// (livestream perf review #1, 2026-12-02).
///
/// Capping the bitrate didn't work: zap.stream's masters list only video
/// variants and carry the sound as a separate `EXT-X-MEDIA TYPE=AUDIO`
/// playlist, so AVPlayer fell back to the lowest video variant (1080p on a
/// one-variant stream): 6.4 Mbps, ~2.9 GB an hour, for something heard
/// with the screen locked. Android gets 0.38 Mbps on the same stream by
/// switching its video track off.
///
/// Best first:
/// 1. An audio-only variant already in the master: just that one.
/// 2. An audio rendition (`EXT-X-MEDIA TYPE=AUDIO` with a URI): one
///    audio-only variant that points at it.
/// 3. Neither (sound muxed into the video): the lowest-bandwidth variant.
///
/// Returns nil for a media playlist (nothing to choose) or a master it
/// cannot read, so the caller plays it unchanged.
enum HLSSoundOnlyMaster {
    /// What a variant of only an audio rendition advertises when the master
    /// doesn't say: a stereo AAC stream's ballpark.
    static let audioBandwidth = 128_000

    static func rewrite(_ playlist: String) -> String? {
        let lines = playlist.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "#EXTM3U" else { return nil }

        var header: [String] = []
        var audioMedia: [String] = []
        var variants: [(info: String, uri: String)] = []
        var index = 1
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                // The variant's URI is the next line that isn't a tag.
                var next = index + 1
                while next < lines.count, lines[next].isEmpty || lines[next].hasPrefix("#") { next += 1 }
                guard next < lines.count else { break }
                variants.append((line, lines[next]))
                index = next + 1
                continue
            }
            if line.hasPrefix("#EXT-X-MEDIA:") {
                if attribute("TYPE", in: line) == "AUDIO" { audioMedia.append(line) }
            } else if line.hasPrefix("#EXT-X-VERSION") || line.hasPrefix("#EXT-X-INDEPENDENT-SEGMENTS") {
                header.append(line)
            }
            index += 1
        }
        guard !variants.isEmpty else { return nil }

        func master(_ body: [String]) -> String {
            (["#EXTM3U"] + header + body).joined(separator: "\n") + "\n"
        }

        // 1. An audio-only variant, with the renditions it may name.
        if let audioOnly = variants.first(where: { codecs(of: $0.info).map(isAudioOnly) ?? false }) {
            return master(audioMedia + [audioOnly.info, audioOnly.uri])
        }

        // 2. The audio rendition as the stream's one variant: the default
        // one, else the first with a playlist of its own.
        let renditions = audioMedia.filter { attribute("URI", in: $0) != nil }
        if let rendition = renditions.first(where: { attribute("DEFAULT", in: $0) == "YES" }) ?? renditions.first,
           let uri = attribute("URI", in: rendition) {
            let group = attribute("GROUP-ID", in: rendition)
            let source = variants.first { group != nil && attribute("AUDIO", in: $0.info) == group } ?? variants[0]
            let audioCodecs = (codecs(of: source.info) ?? []).filter(isAudioCodec)
            var info = "#EXT-X-STREAM-INF:BANDWIDTH=\(audioBandwidth)"
            if !audioCodecs.isEmpty { info += ",CODECS=\"\(audioCodecs.joined(separator: ","))\"" }
            return master([info, uri])
        }

        // 3. The cheapest variant, sound muxed into it.
        let cheapest = variants.min { bandwidth($0.info) < bandwidth($1.info) }!
        return master(audioMedia + [cheapest.info, cheapest.uri])
    }

    // MARK: - Attributes

    /// An attribute's value, quotes removed: `TYPE=AUDIO`, `URI="a.m3u8"`.
    static func attribute(_ name: String, in line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        var rest = line[line.index(after: colon)...]
        while !rest.isEmpty {
            guard let equals = rest.firstIndex(of: "=") else { return nil }
            let key = rest[..<equals].trimmingCharacters(in: .whitespaces)
            rest = rest[rest.index(after: equals)...]
            let value: Substring
            if rest.first == "\"" {
                let body = rest.dropFirst()
                guard let close = body.firstIndex(of: "\"") else { return nil }
                value = body[..<close]
                rest = body[body.index(after: close)...]
            } else {
                let end = rest.firstIndex(of: ",") ?? rest.endIndex
                value = rest[..<end]
                rest = rest[end...]
            }
            if key == name { return String(value) }
            if rest.first == "," { rest = rest.dropFirst() }
        }
        return nil
    }

    private static func codecs(of info: String) -> [String]? {
        attribute("CODECS", in: info).map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
    }

    private static func bandwidth(_ info: String) -> Int {
        attribute("BANDWIDTH", in: info).flatMap(Int.init) ?? .max
    }

    private static let audioCodecPrefixes = ["mp4a", "ac-3", "ec-3", "opus", "flac", "mp3", "alac"]

    static func isAudioCodec(_ codec: String) -> Bool {
        let lower = codec.lowercased()
        return audioCodecPrefixes.contains { lower.hasPrefix($0) }
    }

    private static func isAudioOnly(_ codecs: [String]) -> Bool {
        !codecs.isEmpty && codecs.allSatisfy(isAudioCodec)
    }
}
