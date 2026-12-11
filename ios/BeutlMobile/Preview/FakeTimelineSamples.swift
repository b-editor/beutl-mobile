import Foundation

/// Made-up timelines for ``FakePreviewSource/sample()``: several tracks of elements of every kind, in the colours the
/// desktop's timeline gives them.
enum FakeTimelineSamples {
    /// Colours as Beutl's timeline shows elements, by what they are.
    enum Palette {
        static let video = "#3B82F6"
        static let footage = "#2563EB"
        static let audio = "#22C55E"
        static let music = "#16A34A"
        static let image = "#8B5CF6"
        static let text = "#F59E0B"
        static let shape = "#EC4899"
        static let group = "#14B8A6"
        static let scene = "#EF4444"
        static let other = "#64748B"
    }

    private static func element(
        _ name: String, _ start: Double, _ end: Double, _ kind: RemoteTimelineElementKind, _ color: String,
        enabled: Bool = true, id: String? = nil
    ) -> RemoteTimelineElement {
        RemoteTimelineElement(
            id: id ?? Self.id(for: "\(name)@\(start)"), name: name, start: start, length: end - start, kind: kind,
            color: color, isEnabled: enabled)
    }

    /// A stable GUID-shaped ID, so the same element keeps its ID.
    private static func id(for seed: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in seed.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        let hex = String(format: "%016llx%016llx", hash, hash &* 0x9e37_79b9_7f4a_7c15)
        let chars = Array(hex)
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(chars[$0]) }.joined(separator: "-")
    }

    /// The launch teaser: titles over footage, overlays, a score and sound effects; the music starts before the scene.
    static let launchTeaser: [RemoteTimelineTrack] = [
        RemoteTimelineTrack(index: 0, name: "Titles", elements: [
            element("Logo Reveal", 0, 4, .text, Palette.text),
            element("Coming Soon", 18, 24, .text, Palette.text),
            element("Available Dec 20", 38, 45, .text, Palette.text),
        ]),
        RemoteTimelineTrack(index: 1, name: "Overlays", elements: [
            element("Grain", 0, 45, .image, Palette.image, enabled: false),
        ]),
        RemoteTimelineTrack(index: 2, name: "Light", elements: [
            element("Light Leak", 2, 8, .shape, Palette.shape),
            element("Flash", 12, 12.6, .shape, Palette.shape),
            element("Lens Flare", 29, 33, .shape, Palette.shape),
        ]),
        RemoteTimelineTrack(index: 3, name: "Footage", elements: [
            element("Hero Shot.mp4", 0, 9.5, .video, Palette.footage),
            element("City Night.mov", 9.5, 17, .video, Palette.footage),
            element("Product Spin.mp4", 17, 28, .video, Palette.footage),
            element("Feature Montage", 28, 38, .group, Palette.group),
            element("Finale.mp4", 38, 45, .video, Palette.footage),
        ]),
        RemoteTimelineTrack(index: 4, name: "B-roll", elements: [
            element("Screenshot 01.png", 21, 24.5, .image, Palette.image),
            element("Screenshot 02.png", 24.5, 28, .image, Palette.image),
            element("Intro", 30, 36, .scene, Palette.scene),
        ]),
        RemoteTimelineTrack(index: 5, name: "Music", elements: [
            element("Teaser Theme.wav", -1.5, 46.5, .audio, Palette.music),
        ]),
        RemoteTimelineTrack(index: 6, name: "SFX", elements: [
            element("Whoosh.wav", 8.8, 10, .audio, Palette.audio),
            element("Impact.wav", 17, 18.5, .audio, Palette.audio),
            element("Riser.wav", 34, 38, .audio, Palette.audio),
        ]),
    ]

    /// A ten-minute vlog: shots one after another, B-roll, titles, a voice-over and songs.
    static func travelVlog(duration: Double) -> [RemoteTimelineTrack] {
        var random = SeededRandom(seed: 27)
        let places = ["Fushimi Inari", "Gion", "Kiyomizu-dera", "Arashiyama", "Nishiki Market", "Kinkaku-ji",
                      "Pontocho", "Philosopher's Path", "Kamo River", "Kyoto Station"]
        var shots: [RemoteTimelineElement] = []
        var broll: [RemoteTimelineElement] = []
        var titles: [RemoteTimelineElement] = []
        var voice: [RemoteTimelineElement] = []
        var time = 0.0
        var shot = 1
        while time < duration {
            let length = min(duration - time, random.next(in: 5...16))
            shots.append(element(String(format: "C%04d.MP4", 120 + shot), time, time + length, .video, Palette.footage))
            if shot % 3 == 0 {
                let start = time + length * 0.3
                broll.append(element(
                    String(format: "B-roll %02d.mov", shot / 3), start, min(duration, start + random.next(in: 2...5)),
                    .video, Palette.video, enabled: shot % 9 != 0))
            }
            time += length
            shot += 1
        }
        for (index, start) in stride(from: 4.0, to: duration - 10, by: 61).enumerated() {
            titles.append(element(places[index % places.count], start, start + 5, .text, Palette.text))
        }
        var start = 2.0
        var part = 1
        while start < duration - 20 {
            let length = random.next(in: 12...38)
            voice.append(element("Voice-over \(part).m4a", start, min(duration, start + length), .audio, Palette.audio))
            start += length + random.next(in: 8...30)
            part += 1
        }
        let songs = ["Morning Walk.mp3", "Lanterns.mp3", "Night Train.mp3"]
        let songLength = duration / Double(songs.count)
        return [
            RemoteTimelineTrack(index: 0, name: "Titles", elements: titles),
            RemoteTimelineTrack(index: 1, name: "Map", elements: [
                element("Route Map", 0, 8, .shape, Palette.shape),
                element("Route Map", duration / 2, duration / 2 + 8, .shape, Palette.shape),
            ]),
            RemoteTimelineTrack(index: 2, name: "B-roll", elements: broll),
            RemoteTimelineTrack(index: 3, name: "A-roll", elements: shots),
            RemoteTimelineTrack(index: 4, name: "Voice", elements: voice),
            RemoteTimelineTrack(index: 5, name: "Music", elements: songs.enumerated().map { index, name in
                element(name, Double(index) * songLength, Double(index + 1) * songLength, .audio, Palette.music)
            }),
        ]
    }

    /// A generic scene: footage, a title or two, a shape, and music under it.
    static func generic(duration: Double, seed: UInt64) -> [RemoteTimelineTrack] {
        var random = SeededRandom(seed: seed)
        var footage: [RemoteTimelineElement] = []
        var time = 0.0
        var number = 1
        while time < duration {
            let length = min(duration - time, max(1, duration * random.next(in: 0.08...0.22)))
            footage.append(element("Shot \(number).mp4", time, time + length, .video, Palette.footage))
            time += length
            number += 1
        }
        return [
            RemoteTimelineTrack(index: 0, name: "Titles", elements: [
                element("Title", 0, min(duration, max(2, duration * 0.15)), .text, Palette.text),
                element("Lower Third", duration * 0.45, duration * 0.62, .text, Palette.text),
            ]),
            RemoteTimelineTrack(index: 1, name: "Shapes", elements: [
                element("Background", 0, duration, .shape, Palette.shape),
            ]),
            RemoteTimelineTrack(index: 2, name: "Footage", elements: footage),
            RemoteTimelineTrack(index: 3, name: "Logo", elements: [
                element("Logo.png", duration * 0.8, duration, .image, Palette.image),
            ]),
            RemoteTimelineTrack(index: 4, name: "Music", elements: [
                element("Bed.wav", 0, duration, .audio, Palette.music),
            ]),
        ]
    }
}

/// A small deterministic generator, so the fake timelines look the same each launch.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9e37_79b9_7f4a_7c15 }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
        value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
        return value ^ (value >> 31)
    }

    mutating func next(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + Double(next() >> 11) / Double(1 << 53) * (range.upperBound - range.lowerBound)
    }
}
