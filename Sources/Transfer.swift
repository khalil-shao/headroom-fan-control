import AppKit
import UniformTypeIdentifiers

struct SavedCurve: Codable {
    let version: Int
    let name: String
    let points: [CurvePoint]

    init(name:String, points:[CurvePoint]) {
        version = 1
        self.name = name
        self.points = points
    }

    static func read(_ data:Data, limit:Double) throws -> SavedCurve {
        guard data.count <= 65536 else { throw StoreError.unsupported }
        let file = try JSONDecoder().decode(SavedCurve.self,from:data)
        var config = FanConfig()
        config.points = file.points
        guard file.version == 1, config.valid(limit:limit),
              file.points.first?.temp ?? 91 < 90,
              file.points.allSatisfy({ $0.temp.rounded() == $0.temp && $0.rpm.rounded() == $0.rpm }) else {
            throw StoreError.invalid
        }
        return file
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.prettyPrinted]
        return try encoder.encode(self)
    }
}

extension Panel {
    @objc func exportCurve() {
        window.makeFirstResponder(nil)
        let name = matching(graph.curve).map(Library.label) ?? tr("自定义")
        let item = SavedCurve(name:name, points:graph.curve.points)
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.json]
        picker.nameFieldStringValue = tr("Headroom") + "-" + name.replacingOccurrences(of:"/",with:"-") + ".json"
        picker.beginSheetModal(for:window) { response in
            guard response == .OK, let url = picker.url else { return }
            do { try item.data().write(to:url,options:.atomic) }
            catch { NSAlert(error:error).runModal() }
        }
    }

    @objc func importCurve() {
        window.makeFirstResponder(nil)
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        picker.allowsMultipleSelection = false
        picker.prompt = tr("导入预览")
        picker.beginSheetModal(for:window) { [weak self] response in
            guard response == .OK, let self, let url = picker.url else { return }
            do {
                let file = try FileHandle(forReadingFrom:url)
                defer { try? file.close() }
                let data = try file.read(upToCount:65537) ?? Data()
                let result = try SavedCurve.read(data,limit:self.graph.limit)
                self.checkpoint()
                self.graph.curve.points = result.points
                self.editingName = nil
                self.graph.selected = result.points.count/2
                self.sync()
                self.message(tr("已载入预览，可另存为新曲线或直接应用"))
            } catch {
                self.message(tr("导入失败，请检查 Headroom JSON 格式和转速范围"))
            }
        }
    }
}
