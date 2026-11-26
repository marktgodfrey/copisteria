import Foundation

/// Small mutable XML tree backed by Foundation's streaming parser. XMLDocument is
/// unavailable on iOS, so arrangement and serialization use this platform-neutral tree.
private final class MusicXMLNode: NSObject {
  var name: String
  var attrs: [String: String]
  var text: String = ""
  var children: [MusicXMLNode] = []
  init(_ n: String, _ a: [String: String] = [:]) {
    name = n
    attrs = a
  }
  func child(_ n: String) -> MusicXMLNode? { children.first { $0.name == n } }
  func all(_ n: String) -> [MusicXMLNode] { children.filter { $0.name == n } }
  func value(_ n: String, _ fallback: String = "") -> String { child(n)?.text ?? fallback }
    @discardableResult func add(_ n: String, _ t: String = "", _ a: [String: String] = [:]) -> MusicXMLNode {
    let x = MusicXMLNode(n, a)
    x.text = t
    children.append(x)
    return x
  }
  func clone() -> MusicXMLNode {
    let x = MusicXMLNode(name, attrs)
    x.text = text
    x.children = children.map { $0.clone() }
    return x
  }
  func xml() -> String {
    let aa = attrs.keys.sorted().map { " \($0)=\"\(Self.escape(attrs[$0] ?? ""))\"" }.joined()
    if children.isEmpty && text.isEmpty { return "<\(name)\(aa)/>" }
    return "<\(name)\(aa)>\(Self.escape(text))\(children.map{$0.xml()}.joined())</\(name)>"
  }
  static func escape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
  }
}
private final class MusicXMLBuilder: NSObject, XMLParserDelegate {
  var root: MusicXMLNode?
  var stack = [MusicXMLNode]()
  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName qName: String?, attributes attributeDict: [String: String]
  ) {
    let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
    let n = MusicXMLNode(local, attributeDict)
    if let p = stack.last { p.children.append(n) } else { root = n }
    stack.append(n)
  }
  func parser(
    _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
    qualifiedName qName: String?
  ) {
    if let n = stack.last,
      Set([
        "divisions", "duration", "staff", "staves", "fifths", "mode", "beats", "beat-type", "step",
        "octave", "alter", "voice",
      ]).contains(n.name)
    {
      n.text = n.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if !stack.isEmpty { stack.removeLast() }
  }
  func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
}

/// Native equivalent of `satb.arrange` followed by `registers.fit_registers`.
/// The output contains four shape-note singing parts in the policy order.
enum NativeSingingArrangement {
  private static let names = ["Treble", "Alto", "Tenor", "Bass"]
  private static let steps = Array("CDEFGAB")
  private struct E {
    let node: MusicXMLNode
    var staff: Int
    var voice: String
    var onset: Double
    var duration: Double
    var pitch: Int?
    var alter: Int
    var stem: String?
    var chord: Bool
    var rest: Bool
  }
  private static func parse(_ xml: String) throws -> MusicXMLNode {
    let b = MusicXMLBuilder()
    let p = XMLParser(data: Data(xml.utf8))
    p.delegate = b
    guard p.parse(), let r = b.root, r.name == "score-partwise" else {
      throw err("expected a MusicXML score-partwise document")
    }
    return r
  }
  private static func err(_ s: String) -> NSError {
    NSError(domain: "NativeSingingArrangement", code: 1, userInfo: [NSLocalizedDescriptionKey: s])
  }
  private static func pitch(_ n: MusicXMLNode) throws -> Int? {
    guard let p = n.child("pitch") else { return nil }
    let st = p.value("step")
    let ix = steps.firstIndex(of: Character(st))
    let oct = Int(p.value("octave"))
    guard let ix, let oct else { throw err("unsupported or incomplete MusicXML pitch") }
    return oct * 7 + ix
  }
  private static func parseMeasure(_ m: MusicXMLNode, _ initial: Int) throws -> ([E], Double, Int) {
    var div = initial
    var cursor = 0.0
    var furthest = 0.0
    var last = [String: Double]()
    var out = [E]()
    for n in m.children {
      if n.name == "attributes", let d = n.child("divisions"), let v = Int(d.text), v > 0 {
        div = v
      } else if n.name == "backup" || n.name == "forward" {
        guard let d = Double(n.value("duration")), div > 0 else {
          throw err("MusicXML cursor change lacks duration")
        }
        let dx = d / Double(div)
        cursor += n.name == "forward" ? dx : -dx
        if cursor < -1e-7 { throw err("MusicXML backup moves before measure start") }
        furthest = max(furthest, cursor)
      } else if n.name == "note" {
        let staff = Int(n.value("staff", "1")) ?? 1
        let voice = n.value("voice", "?").trimmingCharacters(in: .whitespacesAndNewlines)
        let chord = n.child("chord") != nil
        let d = (Double(n.value("duration")) ?? 0) / Double(div)
        let key = "\(staff)|\(voice)"
        let at = chord ? (last[key] ?? cursor) : cursor
        let p = try pitch(n)
        let alt = Int(n.child("pitch")?.value("alter", "0") ?? "0") ?? 0
        let rest = n.child("rest") != nil
        out.append(
          E(
            node: n, staff: staff, voice: voice.isEmpty ? "?" : voice, onset: at, duration: d,
            pitch: p, alter: alt, stem: n.child("stem")?.text, chord: chord, rest: rest))
        if !chord {
          last[key] = at
          cursor += d
          furthest = max(furthest, cursor)
        } else {
          furthest = max(furthest, at + d)
        }
      }
    }
    return (out, furthest, div)
  }
  private static func median(_ a: [Int]) -> Int {
    let s = a.sorted()
    return s.isEmpty ? 0 : s[s.count / 2]
  }
  private static func rationalDenominator(_ q: Double) -> Int {
    if abs(q) < 1e-10 { return 1 }
    for d in 1...10080 {
      let x = q * Double(d)
      if abs(x - x.rounded()) < 1e-7 { return d }
    }
    return 10080
  }
  private static func gcd(_ a: Int, _ b: Int) -> Int {
    var x = abs(a)
    var y = abs(b)
    while y != 0 { (x, y) = (y, x % y) }
    return max(1, x)
  }
  private static func lcm(_ a: Int, _ b: Int) -> Int {
    let (v, o) = a.multipliedReportingOverflow(by: b / gcd(a, b))
    return o ? max(a, b) : v
  }
  private static func noteEvents(_ es: [E]) -> [E] { es.filter { $0.pitch != nil && !$0.chord } }
  private static func sourceLine(
    _ e: E, _ events: [E], _ routes: [String: String], _ staff: Int, _ preserve: Bool,
    _ sourceLabel: String, _ ambiguities: inout [String], _ fallback: inout Set<ObjectIdentifier>,
    _ reportedGroups: inout Set<String>
  ) -> String {
    guard e.pitch != nil else {
      if let line = routes[e.voice] { return line }
      let candidates = events.filter { $0.staff == staff && $0.pitch != nil && routes[$0.voice] != nil }
      if let nearest = candidates.min(by: { abs($0.onset - e.onset) < abs($1.onset - e.onset) }) {
        fallback.insert(ObjectIdentifier(e.node))
        ambiguities.append("\(sourceLabel): unvoiced rest assigned to nearest voice")
        return routes[nearest.voice] ?? "upper"
      }
      ambiguities.append("\(sourceLabel): unvoiced rest assigned to upper line")
      return "upper"
    }
    let group = events.filter {
      $0.staff == staff && $0.voice == e.voice && $0.onset == e.onset && $0.pitch != nil
    }
    if e.chord || events.contains(where: { $0.staff == staff && $0.onset == e.onset && $0.chord }) {
      if group.count == 2 && group.contains(where: { $0.chord }) {
        for x in group { fallback.insert(ObjectIdentifier(x.node)) }
        let g = group.map { String(ObjectIdentifier($0.node).hashValue) }.sorted().joined(
          separator: ",")
        if reportedGroups.insert(g).inserted {
          ambiguities.append("\(sourceLabel): fused chord split by pitch")
        }
        if group[0].pitch == group[1].pitch { return e.node === group[0].node ? "upper" : "lower" }
        return (e.pitch ?? 0) == (group.compactMap { $0.pitch }.max() ?? 0) ? "upper" : "lower"
      }
      if group.count > 2 && preserve {
        for x in group { fallback.insert(ObjectIdentifier(x.node)) }
        let g = group.map { String(ObjectIdentifier($0.node).hashValue) }.sorted().joined(
          separator: ",")
        if reportedGroups.insert(g).inserted {
          ambiguities.append("\(sourceLabel): preserved ambiguous chord with \(group.count) notes")
        }
        let stems = Set(group.compactMap { $0.stem }.filter { $0 == "up" || $0 == "down" })
        if stems == Set(["up", "down"]), e.stem == "up" { return "upper" }
        if stems == Set(["up", "down"]), e.stem == "down" { return "lower" }
        let sorted = group.sorted { ($0.pitch ?? 0) < ($1.pitch ?? 0) }
        let mid = (Double(sorted.first?.pitch ?? 0) + Double(sorted.last?.pitch ?? 0)) / 2
        let equal = sorted.filter { Double($0.pitch ?? 0) == mid }
        let upperEqual = Set(
          equal.dropFirst((equal.count + 1) / 2).map { ObjectIdentifier($0.node) })
        return Double(e.pitch ?? 0) > mid
          || (Double(e.pitch ?? 0) == mid && upperEqual.contains(ObjectIdentifier(e.node)))
          ? "upper" : "lower"
      }
    }
    if let line = routes["#\(ObjectIdentifier(e.node).hashValue)"] ?? routes[e.voice] { return line }
    if e.voice == "?" {
      let matches = events.filter { $0.staff == staff && $0.pitch != nil && $0.voice != "?" && abs($0.onset - e.onset) <= e.duration }
      if let nearest = matches.min(by: { abs($0.onset - e.onset) < abs($1.onset - e.onset) }) { return routes[nearest.voice] ?? "upper" }
      fallback.insert(ObjectIdentifier(e.node)); ambiguities.append("\(sourceLabel): unvoiced note routed to upper line")
    }
    return "upper"
  }
  private static func transformedNote(
    _ event: E, _ voice: String, _ octaveShift: Int, _ chord: Bool
  ) -> MusicXMLNode {
    let n = event.node.clone()
    n.children.removeAll {
      $0.name == "staff" || $0.name == "stem" || $0.name == "beam" || $0.name == "chord"
    }
    if chord { n.children.insert(MusicXMLNode("chord"), at: n.child("grace") == nil ? 0 : 1) }
    let v = n.child("voice") ?? n.add("voice")
    v.text = voice
    if let p = n.child("pitch"), let o = p.child("octave"), let x = Int(o.text) {
      o.text = String(x + octaveShift)
    }
    return n
  }

  /// MusicXML's lyric `number` identifies the verse but is not a printed label.
  /// Include the label in the opening text so both the app and exports show it.
  private static func printVerseNumbers(_ root: MusicXMLNode) {
    let parts = root.all("part")
    let verses = Set(parts.flatMap { $0.all("measure") }.flatMap { $0.all("note") }
      .flatMap { $0.all("lyric") }.filter { !$0.value("text").isEmpty }
      .map { $0.attrs["number"] ?? "1" })
    guard verses.count > 1 else { return }
    for part in parts {
      var seen = Set<String>()
      for measure in part.all("measure") {
        for note in measure.all("note") {
          for lyric in note.all("lyric") {
            guard let text = lyric.child("text"), !text.text.isEmpty else { continue }
            let verse = lyric.attrs["number"] ?? "1"
            let key = "\(note.value("voice", "1"))|\(verse)"
            guard seen.insert(key).inserted else { continue }
            if !text.text.hasPrefix("\(verse).") { text.text = "\(verse). \(text.text)" }
          }
        }
      }
    }
  }
  static func arrange(_ musicXML: String) throws -> (musicXML: String, report: String) {
    let root = try parse(musicXML)
    let source = root.all("part")
    let layout: String
    if source.count == 1 {
      layout = "two-staves-one-part"
    } else if source.count == 2 {
      layout = "two-parts-one-staff"
    } else {
      throw err("input must have one two-staff part or two one-staff parts")
    }
    let measures = source.map { $0.all("measure") }
    guard !measures.isEmpty, Set(measures.map { $0.count }).count == 1 else {
      throw err("source parts must have the same measure count")
    }
    let nm = measures[0].count
    if layout == "two-staves-one-part" {
      var found = Set<Int>()
      for m in measures[0] {
        for n in m.children where n.name == "note" {
          if let s = Int(n.value("staff")) { found.insert(s) }
        }
        for a in m.all("attributes") {
          if let n = Int(a.value("staves")) { found.formUnion(1...n) }
        }
      }
      guard found.isSuperset(of: [1, 2]), found.subtracting([1, 2]).isEmpty else {
        throw err("the one-part source must declare or use both staff 1 and staff 2")
      }
    } else {
      for p in source {
        var found = Set<Int>()
        for m in p.all("measure") {
          for n in m.children where n.name == "note" {
            if let s = Int(n.value("staff")) { found.insert(s) }
          }
          for a in m.all("attributes") {
            if let n = Int(a.value("staves")) { found.formUnion(1...n) }
          }
        }
        guard found.subtracting([1]).isEmpty else {
          throw err("each source part must contain one staff")
        }
      }
    }
    for p in source {
      for m in p.all("measure") {
        for a in m.all("attributes") {
          for k in a.all("key") {
            guard let f = Int(k.value("fifths")), (-7...7).contains(f) else {
              throw err("unsupported nontraditional key signature")
            }
            let md = k.value("mode", "major").lowercased()
            guard md == "major" || md == "minor" else { throw err("unsupported MusicXML mode") }
          }
        }
      }
    }
    var d = [Int](repeating: 1, count: source.count)
    var parsed = [[(Int, E)]]()
    var lengths = [Double](repeating: 0, count: nm)
    var staffEvents = [String: [E]]()
    for mi in 0..<nm {
      var row = [(Int, E)]()
      var len = 0.0
      for pi in source.indices {
        let (es, l, dd) = try parseMeasure(measures[pi][mi], d[pi])
        d[pi] = dd
        len = max(len, l)
        row += es.map { (pi, $0) }
        for e in es {
          let key = layout == "two-parts-one-staff" ? "\(pi)|1" : "0|\(e.staff)"
          staffEvents[key, default: []].append(e)
        }
      }
      lengths[mi] = len
      parsed.append(row)
    }
    var route = [String: [String: String]]()
    var ambiguities = [String]()
    var fallbackIDs = Set<ObjectIdentifier>()
    var reportedGroups = Set<String>()
    for (key, all) in staffEvents {
      let keyParts = key.split(separator: "|").compactMap { Int($0) }
      let sourceLabel =
        layout == "two-parts-one-staff"
        ? "source part \((keyParts.first ?? 0)+1)/staff 1"
        : "source part 1/staff \(keyParts.last ?? 1)"
      let pitched = noteEvents(all)
      let ids = Array(Set(pitched.map { $0.voice }.filter { $0 != "?" })).sorted {
        (Int($0) ?? Int.max) < (Int($1) ?? Int.max)
      }
      var r = [String: String]()
      if ids.count > 2 { throw err("staff contains more than two independent source voices") }
      if ids.count == 2 {
        let med = Dictionary(
          uniqueKeysWithValues: ids.map { v in
            (v, median(pitched.filter { $0.voice == v }.compactMap { $0.pitch }))
          })
        var stem = [String: String]()
        for v in ids {
          let ss = pitched.filter { $0.voice == v }.compactMap { $0.stem }
          let ups = ss.filter { $0 == "up" }.count
          let downs = ss.filter { $0 == "down" }.count
          if ups + downs > 0 { stem[v] = ups >= downs ? "up" : "down" }
        }
        if Set(stem.values) == Set(["up", "down"]) {
          for v in ids { r[v] = stem[v] == "up" ? "upper" : "lower" }
        } else if med[ids[0]] != med[ids[1]] {
          let top = ids.max { (med[$0] ?? 0) < (med[$1] ?? 0) }!
          for v in ids { r[v] = v == top ? "upper" : "lower" }
          for e in pitched { fallbackIDs.insert(ObjectIdentifier(e.node)) }
          ambiguities.append("\(sourceLabel): voices separated by median pitch")
        } else if ids.allSatisfy({ Int($0) != nil }) {
          r[ids[0]] = "upper"
          r[ids[1]] = "lower"
          for e in pitched { fallbackIDs.insert(ObjectIdentifier(e.node)) }
          ambiguities.append("\(sourceLabel): equal-pitch source voices routed by voice order")
        } else {
          throw err("staff voices cannot be separated by pitch or stem")
        }
      } else if ids.count == 1 {
        let voice = ids[0]
        let vv = pitched.filter { $0.voice == voice }
        let ups = vv.filter { $0.stem == "up" }
        let downs = vv.filter { $0.stem == "down" }
        if !ups.isEmpty && !downs.isEmpty {
          for e in vv {
            r["#\(ObjectIdentifier(e.node).hashValue)"] = e.stem == "down" ? "lower" : "upper"
            fallbackIDs.insert(ObjectIdentifier(e.node))
          }
          ambiguities.append("\(sourceLabel): one voice split by stem direction")
        } else {
          r[voice] = "upper"
          for e in vv { fallbackIDs.insert(ObjectIdentifier(e.node)) }
          ambiguities.append("\(sourceLabel): only one explicit voice; assigned to upper line")
        }
      } else {
        let ups = pitched.filter { $0.stem == "up" }
        let downs = pitched.filter { $0.stem == "down" }
        if !ups.isEmpty && !downs.isEmpty {
          for e in pitched {
            r["#\(ObjectIdentifier(e.node).hashValue)"] = e.stem == "down" ? "lower" : "upper"
          }
        } else if Set(pitched.compactMap { $0.pitch }).count > 1 {
          let pivot = median(pitched.compactMap { $0.pitch })
          for e in pitched {
            r["#\(ObjectIdentifier(e.node).hashValue)"] = (e.pitch ?? 0) < pivot ? "lower" : "upper"
          }
        } else {
          for e in pitched { r["#\(ObjectIdentifier(e.node).hashValue)"] = "upper" }
          ambiguities.append("\(sourceLabel): voice-less unison routed to upper line")
        }
        for e in pitched { fallbackIDs.insert(ObjectIdentifier(e.node)) }
      }
      route[key] = r
    }
    let mut = root.clone()
    mut.children.removeAll { $0.name == "part" || $0.name == "part-list" }
    let pl = mut.add("part-list")
    for (i, name) in names.enumerated() {
      let sp = pl.add("score-part", "", ["id": "P\(i+1)"])
      sp.add("part-name", name)
    }
    var allPitch = [String: [Int]]()
    var beamsRemoved = 0
    for name in names { allPitch[name] = [] }
    for name in names {
      let part = mut.add("part", "", ["id": "P\(names.firstIndex(of:name)!+1)"])
      var priorKeyState: String? = nil
      var priorTimeState: String? = nil
      for mi in 0..<nm {
        let (srcPart, srcStaff, upper, lower): (Int, Int, String, String)
        if layout == "two-parts-one-staff" {
          let slot = (name == "Tenor" || name == "Alto") ? 0 : 1
          srcPart = slot
          srcStaff = 1
          upper = slot == 0 ? "Tenor" : "Treble"
          lower = slot == 0 ? "Alto" : "Bass"
        } else {
          srcPart = 0
          let slot = (name == "Tenor" || name == "Alto") ? 1 : 2
          srcStaff = slot
          upper = slot == 1 ? "Tenor" : "Treble"
          lower = slot == 1 ? "Alto" : "Bass"
        }
        let key = layout == "two-parts-one-staff" ? "\(srcPart)|1" : "0|\(srcStaff)"
        let rows = parsed[mi].filter { $0.0 == srcPart && $0.1.staff == srcStaff }.map { $0.1 }
        let r = route[key] ?? [:]
        let label =
          layout == "two-parts-one-staff"
          ? "source part \(srcPart+1)/staff 1" : "source part 1/staff \(srcStaff)"
        var lineEvents = rows.filter { e in
          let ln = sourceLine(
            e, rows, r, srcStaff, true, label, &ambiguities, &fallbackIDs, &reportedGroups)
          return (ln == "upper" ? upper : lower) == name
        }
        // A fused chord elsewhere on this staff is evidence that the engraver writes
        // both SATB lines together. Duplicate only isolated, stemless singletons.
        let fusedEvidence = (0..<nm).contains { j in
          let es = parsed[j].filter { $0.0 == srcPart && $0.1.staff == srcStaff }.map { $0.1 }
          let groups = Dictionary(
            grouping: es.filter { $0.pitch != nil }, by: { "\($0.voice)|\($0.onset)" })
          return groups.values.contains { $0.count == 2 && $0.contains(where: { $0.chord }) }
        }
        let voiceIDs = Set(rows.map { $0.voice }.filter { $0 != "?" })
        if fusedEvidence && voiceIDs.count <= 1 {
          for e in rows
          where e.pitch != nil && !e.chord && e.duration > 0 && e.voice != "?"
            && e.node.child("stem") == nil && e.node.child("grace") == nil
            && e.node.attrs["print-object"] != "no"
          {
            let end = e.onset + e.duration
            let overlaps = rows.contains { o in
              o.node !== e.node && o.duration > 0 && e.onset < o.onset + o.duration && o.onset < end
                && (o.pitch != nil
                  || (o.rest && o.node.attrs["print-object"] != "no"
                    && o.node.child("rest")?.attrs["print-object"] != "no"))
            }
            let existing = sourceLine(
              e, rows, r, srcStaff, true, label, &ambiguities, &fallbackIDs, &reportedGroups)
            let other = (existing == "upper" ? lower : upper)
            let msg = "\(label): isolated singleton copied to both lines as an inferred unison"
            if !overlaps && other == name {
              lineEvents.append(e)
              fallbackIDs.insert(ObjectIdentifier(e.node))
              ambiguities.append(msg)
            }
          }
        }
        let m = part.add("measure", "", measures[srcPart][mi].attrs)
        // Carry each source staff's key and meter through the score, as MusicXML does.
        var fifths = "0"
        var beats = "4"
        var beatType = "4"
        var keyTemplate: MusicXMLNode?
        var timeTemplate: MusicXMLNode?
        for prior in 0...mi {
          for a in measures[srcPart][prior].all("attributes") {
            for k in a.all("key")
            where k.attrs["number"] == nil || k.attrs["number"] == String(srcStaff) {
              fifths = k.value("fifths", fifths)
              keyTemplate = k.clone()
            }
            for t in a.all("time")
            where t.attrs["number"] == nil || t.attrs["number"] == String(srcStaff) {
              beats = t.value("beats", beats)
              beatType = t.value("beat-type", beatType)
              timeTemplate = t.clone()
            }
          }
        }
        var divisions = Self.rationalDenominator(lengths[mi])
        for e in lineEvents {
          divisions = Self.lcm(divisions, Self.rationalDenominator(e.onset))
          divisions = Self.lcm(divisions, Self.rationalDenominator(e.duration))
        }
        let keyState = keyTemplate?.xml() ?? fifths
        let timeState = timeTemplate?.xml() ?? "\(beats)/\(beatType)"
        let at = m.add("attributes")
        at.add("divisions", String(divisions))
        if keyState != priorKeyState {
          let k = keyTemplate?.clone() ?? MusicXMLNode("key")
          k.attrs.removeValue(forKey: "number")
          if k.child("fifths") == nil {
            k.add("fifths", fifths)
          } else {
            k.child("fifths")?.text = fifths
          }
          at.children.append(k)
          priorKeyState = keyState
        }
        if timeState != priorTimeState {
          let t = timeTemplate?.clone() ?? MusicXMLNode("time")
          t.attrs.removeValue(forKey: "number")
          if t.child("beats") == nil { t.add("beats", beats) }
          if t.child("beat-type") == nil { t.add("beat-type", beatType) }
          at.children.append(t)
          priorTimeState = timeState
        }
        if mi == 0 {
          let clef = at.add("clef")
          clef.add("sign", name == "Bass" ? "F" : "G")
          clef.add("line", name == "Bass" ? "4" : "2")
        }
        let sorted = lineEvents.sorted {
          if $0.onset != $1.onset { return $0.onset < $1.onset }
          if ($0.duration == 0) != ($1.duration == 0) { return $0.duration == 0 }
          return ($0.pitch ?? -1) < ($1.pitch ?? -1)
        }
        var lanes = [[E]]()
        var ends = [Double]()
        var lastOnsets = [Double?]()
        for e in sorted {
          if let li = lanes.indices.first(where: {
            e.onset >= ends[$0] - 1e-7 || lastOnsets[$0] == e.onset
          }) {
            lanes[li].append(e)
            ends[li] = max(ends[li], e.onset + e.duration)
            lastOnsets[li] = e.onset
          } else {
            if !lanes.isEmpty {
              ambiguities.append("\(name) measure \(mi+1): overlapping events retained in voice 2")
            }
            lanes.append([e])
            ends.append(e.onset + e.duration)
            lastOnsets.append(e.onset)
          }
          if let pitch = e.pitch { allPitch[name, default: []].append(pitch) }
        }
        if lanes.isEmpty {
          lanes = [[]]
          ends = [0]
          lastOnsets = [nil]
        }
        for (li, events) in lanes.enumerated() {
          let voice = String(li + 1)
          var cursor = 0.0
          var laneOnset: Double? = nil
          for e in events {
            if e.onset > cursor + 1e-7 {
              let fw = m.add("forward")
              fw.add("duration", String(Int(((e.onset - cursor) * Double(divisions)).rounded())))
              fw.add("voice", voice)
              cursor = e.onset
            }
            let chord = e.pitch != nil && laneOnset == e.onset && e.duration > 0
            if chord {
              fallbackIDs.insert(ObjectIdentifier(e.node))
              ambiguities.append("\(name) measure \(mi+1): same-onset events rendered as chords")
            }
            let n = transformedNote(e, voice, 0, chord)
            beamsRemoved += e.node.all("beam").count
            if let dur = n.child("duration") {
              dur.text = String(Int((e.duration * Double(divisions)).rounded()))
            }
            m.children.append(n)
            if e.duration > 0 && !chord { cursor = max(cursor, e.onset + e.duration) }
            if e.pitch != nil && e.duration > 0 { laneOnset = e.onset }
          }
          if cursor < lengths[mi] - 1e-8 {
            let forward = m.add("forward")
            forward.add("duration", String(Int(((lengths[mi] - cursor) * Double(divisions)).rounded())))
            forward.add("voice", voice)
          }
          if li + 1 < lanes.count && lengths[mi] > 0 {
            m.add("backup").add("duration", String(Int((lengths[mi] * Double(divisions)).rounded())))
          }
        }
        for barline in measures[srcPart][mi].all("barline") { m.children.append(barline.clone()) }
      }
    }
    // Same automatic shared-key search and range costs as registers.py.
    let major = ["Cb", "Gb", "Db", "Ab", "Eb", "Bb", "F", "C", "G", "D", "A", "E", "B", "F#", "C#"]
    let minor = ["Ab", "Eb", "Bb", "F", "C", "G", "D", "A", "E", "B", "F#", "C#", "G#", "D#", "A#"]
    let natural = [0, 2, 4, 5, 7, 9, 11]
    let bounds: [String: (Int, Int)] = [
      "Tenor": (30, 38), "Alto": (28, 34), "Treble": (30, 38), "Bass": (18, 26),
    ]
    func sourceKey(_ pi: Int, _ staff: Int) -> MusicXMLNode? {
      for m in measures[pi] {
        for a in m.all("attributes") {
          if let k = a.all("key").first(where: { $0.attrs["number"] == String(staff) })
            ?? a.all("key").first(where: { $0.attrs["number"] == nil })
          {
            return k
          }
        }
      }
      return nil
    }
    let tenorSource = (layout == "two-parts-one-staff" ? 0 : 0)
    let tenorStaff = 1
    guard let sourceKeyNode = sourceKey(tenorSource, tenorStaff),
      let sourceFifths = Int(sourceKeyNode.value("fifths")), (-7...7).contains(sourceFifths)
    else { throw err("register fitting needs an initial traditional key signature") }
    let explicitMode = sourceKeyNode.value("mode").lowercased()
    if !explicitMode.isEmpty && explicitMode != "major" && explicitMode != "minor" {
      throw err("unsupported source key mode")
    }
    func lastIdentity(_ name: String) -> (Int, Int)? {
      guard
        let p = mut.child("part-list")?.all("score-part").first(where: {
          $0.value("part-name") == name
        })?.attrs["id"], let part = mut.all("part").first(where: { $0.attrs["id"] == p }),
        let n = part.children.flatMap({ $0.all("note") }).last(where: { $0.child("pitch") != nil }),
        let pp = n.child("pitch"), let s = steps.firstIndex(of: Character(pp.value("step"))),
        let oct = Int(pp.value("octave"))
      else { return nil }
      return (oct * 7 + s, Int(n.child("pitch")?.value("alter", "0") ?? "0") ?? 0)
    }
    let tenorEnd = lastIdentity("Tenor")
    let bassEnd = lastIdentity("Bass")
    var mode = "major"
    var modeReason = "mode uncertain; signature interpreted as major (review needed)"
    if explicitMode == "major" || explicitMode == "minor" {
      mode = explicitMode
      modeReason = "explicit MusicXML mode"
    } else if let t = tenorEnd, let b = bassEnd, t.0 % 7 == b.0 % 7, t.1 == b.1 {
      for m in ["major", "minor"] {
        let nm = (m == "major" ? major : minor)[sourceFifths + 7]
        let tonic = Array(nm)[0]
        let acc = nm.contains("#") ? 1 : (nm.contains("b") ? -1 : 0)
        let si = steps.firstIndex(of: tonic) ?? 0
        if (si, acc) == (t.0 % 7, t.1) {
          mode = m
          modeReason = "tenor and bass cadence agree with tonic"
          break
        }
      }
    }
    func tonic(_ f: Int, _ m: String) -> (Int, Int, String) {
      let label = (m == "minor" ? minor : major)[f + 7]
      let letter = Array(label)[0]
      let alt = label.contains("#") ? 1 : (label.contains("b") ? -1 : 0)
      return (steps.firstIndex(of: letter) ?? 0, alt, label + (m == "minor" ? "m" : ""))
    }
    func registerCost(_ vals: [Int], _ name: String) -> [Int] {
      guard let (lo, hi) = bounds[name], !vals.isEmpty else { return [0, 0, 0] }
      let below = vals.reduce(0) { $0 + max(lo - $1, 0) * max(lo - $1, 0) }
      let above = vals.reduce(0) { $0 + max($1 - hi, 0) * max($1 - hi, 0) }
      if name == "Tenor" {
        return [
          below, above,
          (vals.min()! - lo) * (vals.min()! - lo) + (vals.max()! - hi) * (vals.max()! - hi),
        ]
      }
      let center = name == "Alto" ? 30 : (lo + hi) / 2
      return [below + above, vals.reduce(0) { $0 + abs($1 - center) }, 0]
    }
    // arrange() first shifts each vocal line within +/-2 octaves; register fitting then
    // searches a further +/-3 octaves after transposition, exactly as the Python pipeline.
    var initialShifts = [String: Int]()
    for name in names {
      let (lo, hi) = name == "Bass" ? (18, 26) : (30, 38)
      let center = (lo + hi) / 2
      let vals = allPitch[name] ?? []
      initialShifts[name] =
        (-2...2).min { a, b in
          func initialCost(_ s: Int) -> [Int] {
            let shifted = vals.map { $0 + s * 7 }
            let outside = shifted.reduce(0) {
              $0 + max(lo - $1, 0, max(0, $1 - hi)) * max(lo - $1, 0, max(0, $1 - hi))
            }
            return [outside, shifted.reduce(0) { $0 + abs($1 - center) }, abs(s)]
          }
          let ca = initialCost(a)
          let cb = initialCost(b)
          return ca != cb ? ca.lexicographicallyPrecedes(cb) : abs(a) < abs(b)
        } ?? 0
    }
    let origin = tonic(sourceFifths, mode)
    var best: [Int]? = nil
    var bestKey = sourceFifths
    var bestSemis = 0
    var bestDiatonic = 0
    var bestShifts = [String: Int]()
    var bestNames = names.map { ($0, allPitch[$0] ?? []) }
    for f in -7...7 {
      let target = tonic(f, mode)
      var intervals = [(Int, Int)]()
      for oct in -1...1 {
        intervals.append(
          (
            natural[target.0] + target.1 + 12 * oct - natural[origin.0] - origin.1,
            target.0 + 7 * oct - origin.0
          ))
      }
      let interval = intervals.min {
        if abs($0.0) != abs($1.0) { return abs($0.0) < abs($1.0) }
        return abs($0.1) < abs($1.1)
      }!
      let keyDelta = f - sourceFifths
      if measures.flatMap({ $0 }).contains(where: { m in
        m.all("attributes").flatMap { $0.all("key") }.contains {
          guard let old = Int($0.value("fifths")) else { return true }
          return !(-7...7).contains(old + keyDelta)
        }
      }) {
        continue
      }
      var spellingsSupported = true
      for p in mut.all("part") {
        let partName =
          mut.child("part-list")?.all("score-part").first(where: { $0.attrs["id"] == p.attrs["id"] }
          )?.value("part-name") ?? ""
        for n in p.children.flatMap({ $0.all("note") }) {
          guard let pi = n.child("pitch"),
            let sx = steps.firstIndex(of: Character(pi.value("step"))),
            let octave = Int(pi.value("octave"))
          else { continue }
          let initShift = initialShifts[partName] ?? 0
          let dia = octave * 7 + sx + initShift * 7 + interval.1
          let oct = dia / 7
          let ni = dia % 7
          let oldAlt = Int(pi.value("alter", "0")) ?? 0
          let chrom = (octave + 1) * 12 + natural[sx] + oldAlt + initShift * 12 + interval.0
          let alt = chrom - ((oct + 1) * 12 + natural[ni])
          if !(-2...2).contains(alt) {
            spellingsSupported = false
            break
          }
        }
        if !spellingsSupported { break }
      }
      if !spellingsSupported { continue }
      var shifts = [String: Int]()
      var moved = [String: [Int]]()
      for name in names {
        let initShift = initialShifts[name] ?? 0
        let vals = (allPitch[name] ?? []).map { $0 + initShift * 7 + interval.1 }
        moved[name] = vals
        shifts[name] =
          (-3...3).min { a, b in
            let ca = registerCost(vals.map { $0 + a * 7 }, name)
            let cb = registerCost(vals.map { $0 + b * 7 }, name)
            return ca != cb ? ca.lexicographicallyPrecedes(cb) : abs(a) < abs(b)
          } ?? 0
      }
      let ct = registerCost((moved["Tenor"] ?? []).map { $0 + (shifts["Tenor"] ?? 0) * 7 }, "Tenor")
      let ca = registerCost((moved["Alto"] ?? []).map { $0 + (shifts["Alto"] ?? 0) * 7 }, "Alto")
      let cr =
        registerCost((moved["Treble"] ?? []).map { $0 + (shifts["Treble"] ?? 0) * 7 }, "Treble")[0]
        + registerCost((moved["Bass"] ?? []).map { $0 + (shifts["Bass"] ?? 0) * 7 }, "Bass")[0]
      var score = ct
      score.append(ca[0])
      score.append(cr)
      score.append(abs(f))
      score.append(abs(interval.0))
      let isBetter: Bool = {
        guard let prior = best else { return true }
        return score.lexicographicallyPrecedes(prior)
      }()
      if isBetter {
        best = score
        bestKey = f
        bestSemis = interval.0
        bestDiatonic = interval.1
        bestShifts = shifts
        bestNames = names.map { name in
          let xs = moved[name] ?? []
          let sh = shifts[name] ?? 0
          return (name, xs.map { $0 + sh * 7 })
        }
      }
    }
    guard best != nil else { throw err("no supported key spelling can fit this score") }
    // Re-spell every note using the chosen chromatic and diatonic interval, then fit its part octave.
    for p in mut.all("part") {
      let name =
        mut.child("part-list")?.all("score-part").first(where: { $0.attrs["id"] == p.attrs["id"] })?
        .value("part-name") ?? ""
      var activeFifths = bestKey
      var activeMode = mode
      for measure in p.all("measure") {
        for a in measure.all("attributes") {
          for k in a.all("key") {
            if let f = k.child("fifths"), let old = Int(f.text) {
              let changed = old + bestKey - sourceFifths
              guard (-7...7).contains(changed) else {
                throw err("transposed key exceeds conventional range")
              }
              f.text = String(changed)
              activeFifths = changed
            }
            if k.child("mode") == nil { k.add("mode", mode) }
            if let m = k.child("mode"), !m.text.isEmpty {
              activeMode = m.text.lowercased()
              if activeMode != "major" && activeMode != "minor" {
                throw err("unsupported MusicXML mode")
              }
            }
          }
        }
        let activeTonic = tonic(max(-7, min(7, activeFifths)), activeMode)
        let relativeMajor = (activeTonic.0 + (activeMode == "minor" ? 2 : 0)) % 7
        for n in measure.all("note") {
          guard let pitch = n.child("pitch"), let se = pitch.child("step"),
            let oi = pitch.child("octave"), let ix = steps.firstIndex(of: Character(se.text)),
            let oct = Int(oi.text)
          else { continue }
          let oldAlter = Int(pitch.value("alter", "0")) ?? 0
          let initShift = initialShifts[name] ?? 0
          let chromatic = (oct + 1) * 12 + natural[ix] + oldAlter + bestSemis + 12 * initShift
          let diatonic = oct * 7 + ix + bestDiatonic + 7 * initShift
          let newOct = diatonic / 7
          let newIx = diatonic % 7
          let newAlter = chromatic - ((newOct + 1) * 12 + natural[newIx])
          se.text = String(steps[newIx])
          oi.text = String(newOct + (bestShifts[name] ?? 0))
          if newAlter == 0 {
            pitch.children.removeAll { $0.name == "alter" }
          } else if let al = pitch.child("alter") {
            al.text = String(newAlter)
          } else {
            let al = MusicXMLNode("alter")
            al.text = String(newAlter)
            pitch.children.insert(
              al,
              at: max(
                0, pitch.children.firstIndex(where: { $0.name == "octave" }) ?? pitch.children.count
              ))
          }
          if let accidental = n.child("accidental") {
            accidental.text =
              [-2: "flat-flat", -1: "flat", 0: "natural", 1: "sharp", 2: "double-sharp"][newAlter]
              ?? "natural"
          }
          let degree = ((newIx - relativeMajor) % 7 + 7) % 7
          let shape = ["fa", "so", "la", "fa", "so", "la", "mi"][degree]
          if let head = n.child("notehead") {
            head.text = shape
            head.attrs.removeValue(forKey: "smufl")
          } else {
            let head = MusicXMLNode("notehead")
            head.text = shape
            let order = ["notehead-text", "staff", "beam", "notations", "lyric", "play", "listen"]
            let at = n.children.firstIndex(where: { order.contains($0.name) }) ?? n.children.count
            n.children.insert(head, at: at)
          }
        }
      }
    }
    var ranges = [String: [String]]()
    for p in mut.all("part") {
      let name =
        mut.child("part-list")?.all("score-part").first(where: { $0.attrs["id"] == p.attrs["id"] })?
        .value("part-name") ?? ""
      var notes = [(Int, String)]()
      for n in p.children.flatMap({ $0.all("note") }) {
        guard let pi = n.child("pitch"), let si = steps.firstIndex(of: Character(pi.value("step"))),
          let oct = Int(pi.value("octave"))
        else { continue }
        let alt = Int(pi.value("alter", "0")) ?? 0
        let suffix = [-2: "bb", -1: "b", 0: "", 1: "#", 2: "##"][alt] ?? "(\(alt))"
        notes.append((oct * 7 + si, String(steps[si]) + suffix + String(oct)))
      }
      let ordered = notes.sorted { $0.0 < $1.0 }
      ranges[name] = ordered.isEmpty ? [] : [ordered.first!.1, ordered.last!.1]
    }
    let combinedShifts = Dictionary(
      uniqueKeysWithValues: names.map { ($0, (initialShifts[$0] ?? 0) + (bestShifts[$0] ?? 0)) })
    var seenMessages = Set<String>()
    ambiguities = ambiguities.filter { seenMessages.insert($0).inserted }
    let reportObject: [String: Any] = [
      "layout": layout, "octave_shifts": combinedShifts, "fallback_notes": fallbackIDs.count,
      "ambiguities": ambiguities, "beams_removed": beamsRemoved,
      "review_needed_count": fallbackIDs.count, "initial_octave_shifts": initialShifts,
      "register_fit": [
        "source_key": origin.2, "source_mode_reason": modeReason,
        "target_key": tonic(bestKey, mode).2, "semitones": bestSemis,
        "diatonic_steps": bestDiatonic, "octave_adjustments": bestShifts, "ranges": ranges,
        "tenor_below_E4": (bestNames.first { $0.0 == "Tenor" }?.1 ?? []).filter { $0 < 30 }.count,
        "tenor_above_F5": (bestNames.first { $0.0 == "Tenor" }?.1 ?? []).filter { $0 > 38 }.count,
        "explicit_target": false, "mode_needs_review": modeReason.contains("uncertain"),
      ],
    ]
    let reportData = try JSONSerialization.data(
      withJSONObject: reportObject, options: [.prettyPrinted, .sortedKeys])
    let report = String(decoding: reportData, as: UTF8.self)
    printVerseNumbers(mut)
    return ("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + mut.xml(), report)
  }
}
