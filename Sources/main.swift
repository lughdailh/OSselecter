import AppKit
import Foundation
import ServiceManagement

struct SystemVolume: Codable, Equatable {
  var uuid: String
  var name: String
  var path: String
  var device: String
  var version: String
  var current: Bool
  var groupID: String
  var dataPath: String?
  var dataUUID: String?
}
struct SavedSystem: Codable {
  var uuid: String
  var name: String
  var lastPath: String
}
struct Result {
  var status: Int32
  var output: Data
  var text: String { String(decoding: output, as: UTF8.self) }
}
func run(_ tool: String, _ args: [String]) -> Result {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: tool)
  p.arguments = args
  let pipe = Pipe()
  p.standardOutput = pipe
  p.standardError = pipe
  p.standardInput = FileHandle.nullDevice
  do {
    try p.run()
    let d = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return Result(status: p.terminationStatus, output: d)
  } catch { return Result(status: -1, output: Data(error.localizedDescription.utf8)) }
}
func plist(_ args: [String]) -> [String: Any]? {
  let r = run("/usr/sbin/diskutil", args)
  guard r.status == 0 else { return nil }
  return (try? PropertyListSerialization.propertyList(from: r.output, options: [], format: nil))
    as? [String: Any]
}
func info(_ id: String) -> [String: Any]? { plist(["info", "-plist", id]) }
func discover() -> [SystemVolume] {
  guard let root = info("/"), let tree = plist(["apfs", "list", "-plist"]),
    let containers = tree["Containers"] as? [[String: Any]]
  else { return [] }
  guard let group = root["APFSVolumeGroupID"] as? String, UUID(uuidString: group) != nil else {
    return []
  }
  var result: [SystemVolume] = []
  for container in containers {
    guard let volumes = container["Volumes"] as? [[String: Any]] else { continue }
    let data = volumes.filter { ($0["Roles"] as? [String] ?? []).contains("Data") }.compactMap {
      v -> [String: Any]? in
      guard let id = v["DeviceIdentifier"] as? String else { return nil }
      return info(id)
    }
    for v in volumes where (v["Roles"] as? [String] ?? []).contains("System") {
      guard let uuid = v["APFSVolumeUUID"] as? String,
        let device = v["DeviceIdentifier"] as? String, let name = v["Name"] as? String,
        let detail = info(device)
      else { continue }
      guard let vg = detail["APFSVolumeGroupID"] as? String, UUID(uuidString: vg) != nil,
        UUID(uuidString: uuid) != nil, detail["VolumeUUID"] as? String == uuid
      else { continue }
      let current = vg == group
      let path = current ? "/" : (detail["MountPoint"] as? String ?? "")
      guard !path.isEmpty else { continue }
      let versionFile = URL(fileURLWithPath: path).appendingPathComponent(
        "System/Library/CoreServices/SystemVersion.plist")
      guard let versionData = try? Data(contentsOf: versionFile),
        let versionPlist = try? PropertyListSerialization.propertyList(
          from: versionData, options: [], format: nil) as? [String: Any],
        let version = versionPlist["ProductVersion"] as? String
      else { continue }
      let matches = data.filter { $0["APFSVolumeGroupID"] as? String == vg }
      let pair = matches.count == 1 ? matches.first : nil
      let dataPath = pair?["MountPoint"] as? String
      result.append(
        .init(
          uuid: uuid, name: name, path: path, device: device, version: version, current: current,
          groupID: vg, dataPath: dataPath, dataUUID: pair?["VolumeUUID"] as? String))
    }
  }
  return result.sorted {
    if $0.current != $1.current { return $0.current }
    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
  }
}
func validTarget(uuid: String, from volumes: [SystemVolume]) -> SystemVolume? {
  let matches = volumes.filter { $0.uuid == uuid }
  guard volumes.contains(where: { $0.current }), matches.count == 1, let v = matches.first,
    !v.current, v.path.hasPrefix("/Volumes/"), info(v.path)?["VolumeUUID"] as? String == uuid
  else { return nil }
  return v
}
func verifyDefault(_ target: SystemVolume) -> Bool {
  let r = run("/usr/sbin/bless", ["--getBoot"])
  let path = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
  return r.status == 0 && (path == "/dev/" + target.device || path == target.device)
    && info(path)?["VolumeUUID"] as? String == target.uuid
    && validTarget(uuid: target.uuid, from: discover()) == target
}

// Shared by diagnostics and the authorized command. Pin the mount while
// checking the device, then resolve its UUID again after the password dialog.
let mountCheck = """
  set -eu
  cd -P "$1"
  test "$PWD" = "$1"
  test "$(/usr/bin/stat -f %d .)" = "$(/usr/bin/stat -f %r "/dev/$2")"
  test "$(/usr/sbin/diskutil info -plist "$1" | /usr/bin/plutil -extract VolumeUUID raw -o - -)" = "$3"
  """
func selectBoot(_ v: SystemVolume) -> Result {
  let script = """
    on run argv
        set cmd to "/bin/sh -c " & quoted form of (item 1 of argv) & " sh"
        repeat with i from 2 to 4
            set cmd to cmd & " " & quoted form of (item i of argv)
        end repeat
        do shell script cmd with administrator privileges
    end run
    """
  let command = mountCheck + "\nexec /usr/sbin/bless --mount \"$1\" --setBoot"
  return run("/usr/bin/osascript", ["-e", script, command, v.path, v.device, v.uuid])
}
let settingsURL = URL(
  string: "x-apple.systempreferences:com.apple.Startup-Disk-Settings.extension")!
@MainActor func openStartupDisk() { NSWorkspace.shared.open(settingsURL) }
let appName = "OSselecter"
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  let menu = NSMenu()
  var stored: [SavedSystem] = []
  var volumes: [SystemVolume] = []
  var busy = false
  let defaults = UserDefaults.standard
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    if let btn = item.button {
      btn.image = NSImage(
        systemSymbolName: "internaldrive.fill", accessibilityDescription: "OSselecter")
      btn.imagePosition = .imageLeft
      btn.title = "OS"
      btn.toolTip = "OSselecter – discos d’arrencada"
    }
    menu.delegate = self
    item.menu = menu
    if let data = defaults.data(forKey: "systems"),
      let saved = try? JSONDecoder().decode([SavedSystem].self, from: data)
    {
      stored = saved
    } else {
      stored = discover().map { .init(uuid: $0.uuid, name: $0.name, lastPath: $0.path) }
      persist()
    }
    rebuild()
  }
  func persist() {
    if let payload = try? JSONEncoder().encode(stored) { defaults.set(payload, forKey: "systems") }
  }
  func menuWillOpen(_ menu: NSMenu) { if !busy { rebuild() } }
  @discardableResult func addItem(
    _ text: String, _ action: Selector?, obj: String? = nil, in m: NSMenu? = nil,
    enabled: Bool = true
  ) -> NSMenuItem {
    let x = NSMenuItem(title: text, action: action, keyEquivalent: "")
    x.target = self
    x.representedObject = obj
    x.isEnabled = enabled
    (m ?? menu).addItem(x)
    return x
  }
  func rebuild() {
    volumes = discover()
    menu.removeAllItems()
    menu.autoenablesItems = false
    addItem(appName, nil, enabled: false)
    if let current = volumes.first(where: { $0.current }) {
      addItem("En execució: \(current.name) · macOS \(current.version)", nil, enabled: false)
    }
    menu.addItem(.separator())
    for saved in stored {
      if let volume = volumes.first(where: { $0.uuid == saved.uuid }) {
        let m = addItem(
          volume.current ? "\(saved.name) · actiu" : "Reinicia a \(saved.name) · \(volume.version)",
          #selector(selectSystem(_:)), obj: saved.uuid, enabled: !volume.current && !busy)
        m.state = volume.current ? .on : .off
        m.toolTip = volume.path
      } else {
        addItem("\(saved.name) · no disponible", nil, enabled: false)
      }
    }
    if stored.isEmpty { addItem("Cap sistema afegit", nil, enabled: false) }
    menu.addItem(.separator())
    let addMenu = NSMenu()
    addMenu.autoenablesItems = false
    for volume in volumes where !stored.contains(where: { $0.uuid == volume.uuid }) {
      addItem(
        "\(volume.name) · \(volume.version)", #selector(addDiscovered(_:)), obj: volume.uuid,
        in: addMenu)
    }
    addItem("Tria volum o carpeta…", #selector(chooseFolder), in: addMenu)
    let add = NSMenuItem(title: "Afegeix un sistema", action: nil, keyEquivalent: "")
    add.submenu = addMenu
    menu.addItem(add)
    let manage = NSMenu()
    manage.autoenablesItems = false
    for saved in stored {
      addItem(
        "Prepara ZIP per a \(saved.name)…", #selector(exportCopy(_:)), obj: saved.uuid, in: manage,
        enabled: !busy && volumes.contains { $0.uuid == saved.uuid && !$0.current })
      addItem(
        "Canvia el nom de \(saved.name)…", #selector(renameSystem(_:)), obj: saved.uuid, in: manage)
      addItem(
        "Treu \(saved.name) de la llista", #selector(removeSystem(_:)), obj: saved.uuid, in: manage)
    }
    if !stored.isEmpty {
      let edit = NSMenuItem(title: "Gestiona la llista", action: nil, keyEquivalent: "")
      edit.submenu = manage
      menu.addItem(edit)
    }
    addItem("Actualitza els discos", #selector(refresh))
    addItem("Obre Disc d’arrencada d’Apple…", #selector(settings))
    let login = addItem(
      SMAppService.mainApp.status == .enabled
        ? "Obre a l’inici de sessió ✓" : "Obre a l’inici de sessió", #selector(toggleLogin))
    login.state = SMAppService.mainApp.status == .enabled ? .on : .off
    menu.addItem(.separator())
    addItem("Surt d’OSselecter", #selector(quit))
  }
  @objc func refresh() { rebuild() }
  @objc func settings() { openStartupDisk() }
  @objc func quit() { NSApp.terminate(nil) }
  func alert(_ title: String, _ detail: String) {
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = title
    a.informativeText = detail
    a.addButton(withTitle: "D’acord")
    a.runModal()
  }
  func add(_ volume: SystemVolume) {
    if !stored.contains(where: { $0.uuid == volume.uuid }) {
      stored.append(.init(uuid: volume.uuid, name: volume.name, lastPath: volume.path))
      persist()
    }
    rebuild()
    guard !volume.current else { return }
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = "Vols preparar una còpia per a \(volume.name)?"
    a.informativeText =
      "Pots triar on desar un ZIP amb l’app i les instruccions. També ho pots fer més tard a Gestiona la llista."
    a.addButton(withTitle: "Ara no")
    a.addButton(withTitle: "Tria una carpeta…")
    if a.runModal() == .alertSecondButtonReturn { chooseDestination(volume.uuid) }
  }
  @objc func addDiscovered(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String,
      let v = discover().first(where: { $0.uuid == id })
    else { return }
    add(v)
  }
  @objc func chooseFolder() {
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: "/Volumes")
    panel.prompt = "Afegeix"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let resolved = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume ?? url
    let chosen = resolved.standardizedFileURL.resolvingSymlinksInPath().path
    if let v = discover().first(where: {
      URL(fileURLWithPath: $0.path).standardizedFileURL.resolvingSymlinksInPath().path == chosen
    }) {
      add(v)
    } else {
      alert(
        "No és un sistema macOS disponible",
        "Selecciona el volum de sistema macOS muntat (no el volum Data ni una carpeta de dades).")
    }
  }
  @objc func renameSystem(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String,
      let i = stored.firstIndex(where: { $0.uuid == id })
    else { return }
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = "Nom visible"
    let field = NSTextField(string: stored[i].name)
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    a.accessoryView = field
    a.addButton(withTitle: "Desa")
    a.addButton(withTitle: "Cancel·la")
    if a.runModal() == .alertFirstButtonReturn {
      let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      if !name.isEmpty {
        stored[i].name = name
        persist()
        rebuild()
      }
    }
  }
  @objc func removeSystem(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    stored.removeAll { $0.uuid == id }
    persist()
    rebuild()
  }
  @objc func toggleLogin() {
    do {
      if SMAppService.mainApp.status == .enabled {
        try SMAppService.mainApp.unregister()
      } else {
        try SMAppService.mainApp.register()
      }
      rebuild()
      if SMAppService.mainApp.status == .requiresApproval {
        alert(
          "Cal donar permís a macOS",
          "A Configuració del sistema, permet OSselecter als elements d’inici de sessió.")
      }
    } catch { alert("No s’ha pogut canviar l’inici de sessió", error.localizedDescription) }
  }
  @objc func exportCopy(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    chooseDestination(id)
  }
  func chooseDestination(_ id: String) {
    guard !busy, let v = validTarget(uuid: id, from: discover()), let mount = v.dataPath,
      dataRoot(v) != nil
    else {
      alert(
        "Destí no disponible",
        "Comprova que el macOS i el seu volum de dades estiguin muntats i desbloquejats.")
      return
    }
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: mount)
    panel.message =
      "Tria una carpeta del volum de dades de \(v.name) per desar OSselecter.zip. No s’instal·larà automàticament."
    panel.prompt = "Desa el ZIP"
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    do {
      try exportArchive(v, folder)
      alert("Còpia preparada", folder.appendingPathComponent("OSselecter.zip").path)
    } catch { alert("No s’ha desat el ZIP", error.localizedDescription) }
  }
  @objc func selectSystem(_ sender: NSMenuItem) {
    guard !busy, let id = sender.representedObject as? String,
      let target = validTarget(uuid: id, from: discover())
    else {
      alert("Sistema no disponible", "Actualitza la llista i comprova que el disc està connectat.")
      return
    }
    NSApp.activate(ignoringOtherApps: true)
    let a = NSAlert()
    a.messageText = "Reinicia a \(target.name)?"
    a.informativeText =
      "UUID: \(target.uuid)\nDisc: \(target.path) · macOS \(target.version). Es convertirà en el disc d’arrencada per defecte fins que en triïs un altre. Desa abans el treball obert. macOS et pot demanar autorització."
    a.addButton(withTitle: "Cancel·la")
    a.addButton(withTitle: "Canvia i reinicia")
    guard a.runModal() == .alertSecondButtonReturn else { return }
    // Re-discover by immutable APFS UUID; don't trust a stale path/name.
    guard let fresh = validTarget(uuid: id, from: discover()), fresh == target else {
      alert("El disc ha canviat", "No s'ha fet cap reinici. Torna a seleccionar el disc.")
      return
    }
    busy = true
    rebuild()
    DispatchQueue.global(qos: .userInitiated).async {
      let r = selectBoot(fresh)
      let verified = r.status == 0 && verifyDefault(fresh)
      DispatchQueue.main.async {
        defer {
          self.busy = false
          self.rebuild()
        }
        if !verified {
          let detail =
            (r.status == 0
              ? "macOS no ha confirmat el disc predeterminat."
              : r.text.trimmingCharacters(in: .whitespacesAndNewlines))
          self.alert(
            "No s’ha reiniciat", "Cal completar el canvi amb Disc d’arrencada d’Apple. \(detail)")
          openStartupDisk()
          return
        }
        // Standard, save-aware macOS restart, never a forced shutdown.
        guard verifyDefault(fresh) else {
          self.alert("No s’ha reiniciat", "Comprova el disc seleccionat.")
          openStartupDisk()
          return
        }
        let restart = run(
          "/usr/bin/osascript", ["-e", "tell application \"System Events\" to restart"])
        if restart.status != 0 {
          self.alert(
            "Disc d’arrencada seleccionat",
            "Reinicia des del menú Apple per arrencar a \(fresh.name).")
        }
      }
    }
  }
}

func dataRoot(_ v: SystemVolume) -> URL? {
  guard !v.current, let mount = v.dataPath, mount.hasPrefix("/Volumes/"), let uuid = v.dataUUID,
    let detail = info(mount), detail["VolumeUUID"] as? String == uuid,
    detail["MountPoint"] as? String == mount,
    detail["APFSVolumeGroupID"] as? String == v.groupID
  else { return nil }
  return URL(fileURLWithPath: mount)
}

func verifiedArchive(source: URL, work: URL) throws -> Data {
  let fm = FileManager.default
  let content = work.appendingPathComponent("OSselecter")
  let archive = work.appendingPathComponent("OSselecter.zip")
  let check = work.appendingPathComponent("check")
  let restored = check.appendingPathComponent("OSselecter/OSselecter.app")
  func signed(_ url: URL) -> Bool {
    run(
      "/usr/bin/codesign",
      ["--verify", "--deep", "--strict", "-R=identifier org.osselecter.app", url.path]
    ).status == 0
  }
  let failure = NSError(
    domain: "OSselecter", code: 1,
    userInfo: [NSLocalizedDescriptionKey: "No s’ha pogut verificar l’app o el ZIP."])
  guard signed(source) else { throw failure }
  try fm.createDirectory(at: content, withIntermediateDirectories: false)
  try fm.copyItem(at: source, to: content.appendingPathComponent("OSselecter.app"))
  let instructions = """
    OSselecter · Apple Silicon · macOS 13 o posterior
    Si vols instal·lar l’app, arrossega OSselecter.app a Aplicacions sense substituir una còpia existent.
    Obre-la i busca OS a la barra de menús. L’inici de sessió és opcional.
    Signatura local ad hoc. Si macOS la bloqueja, no desactivis cap protecció.
    Codi i instruccions: https://github.com/lughdailh/OSselecter
    """
  try instructions.write(
    to: content.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
  guard
    run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", content.path, archive.path])
      .status == 0,
    run("/usr/bin/ditto", ["-x", "-k", archive.path, check.path]).status == 0,
    signed(restored),
    run("/usr/bin/diff", ["-qr", "--no-dereference", source.path, restored.path]).status == 0
  else { throw failure }
  return try Data(contentsOf: archive)
}

func exportArchive(_ v: SystemVolume, _ folder: URL) throws {
  let fm = FileManager.default
  let error = NSError(
    domain: "OSselecter", code: 2,
    userInfo: [
      NSLocalizedDescriptionKey:
        "Tria una carpeta accessible del volum de dades correcte, sense cap OSselecter.zip preexistent."
    ])
  let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(
    at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? fm.removeItem(at: work) }
  let bytes = try verifiedArchive(source: Bundle.main.bundleURL, work: work)
  guard validTarget(uuid: v.uuid, from: discover()) == v, let root = dataRoot(v),
    folder.path == folder.resolvingSymlinksInPath().path,
    folder.path == root.path || folder.path.hasPrefix(root.path + "/")
  else { throw error }
  let dir = open(folder.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW)
  guard dir >= 0 else { throw error }
  defer { close(dir) }
  var base = stat()
  var actual = stat()
  guard stat(root.path, &base) == 0, fstat(dir, &actual) == 0, actual.st_dev == base.st_dev,
    dataRoot(v) == root
  else { throw error }
  let fd = openat(dir, "OSselecter.zip", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
  guard fd >= 0 else { throw error }
  let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  try file.write(contentsOf: bytes)
  try file.synchronize()
  try file.close()
}

// Read-only diagnostics: no launch, privileged command or restart.
let args = CommandLine.arguments
if args.contains("--list") {
  let e = JSONEncoder()
  e.outputFormatting = [.prettyPrinted, .sortedKeys]
  print(String(decoding: (try! e.encode(discover())), as: UTF8.self))
  exit(0)
}
if args.count == 3 && args[1] == "--dry-run" {
  guard let target = validTarget(uuid: args[2], from: discover()),
    run("/bin/sh", ["-c", mountCheck, "sh", target.path, target.device, target.uuid]).status == 0
  else {
    fputs("Invalid, unavailable or active target\n", stderr)
    exit(2)
  }
  print(
    "Would select \(target.name), UUID \(target.uuid), device \(target.device) and only restart after verified selection. No changes."
  )
  exit(0)
}
MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.run()
}
