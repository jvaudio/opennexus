import CoreGraphics
import Foundation
import NexusAI
import NexusCore
import NexusScene

/// The AI+ sheets (artboard 52).
public enum AISheet: Equatable, Sendable {
    case translate
    case mask
    case sticker(NodeID)
    case record
    case removeBackground(NodeID)
}

extension CanvasController {
    public func openAISheet(_ s: AISheet) {
        if mode == .edit { commitEdit() }
        switch s {
        case .translate, .mask, .removeBackground: break
        // Speech recognition isn't the model: without it there are only no key points.
        case .record: aiNotice = nil
        // The rest use Apple's model, whatever provider is chosen.
        default: guard aiCanRun(onDevice: true) else { return }
        }
        aiSheet = s
    }

    public func closeAISheet() { aiSheet = nil }

    /// Whether a recording's key points can be made: by the model that answers what nobody asked for.
    var keyPointsCanRun: Bool { ownAIAvailability.canRun }

    // MARK: Translate map

    /// The map's dominant language.
    public var mapLanguage: Locale.Language { MapTranslator.language(of: canvas) }

    /// Writes a translated copy as a new canvas; the original stays. One step.
    public func translateMap(to target: Locale.Language, options: MapTranslator.Options) async {
        let c = canvas
        let source = mapLanguage
        do {
            let table = try await MapTranslator.translate(MapTranslator.strings(c, options), from: source, to: target)
            let name = Locale.current.localizedString(forLanguageCode: target.languageCode?.identifier ?? "") ?? ""
            let copy = MapTranslator.translatedCopy(
                c, options, translations: table, id: store.model.makeCanvasID(), language: name)
            guard addCanvas(copy) else { return }
            showToast(Loc.f("Translated to %@ · new canvas", name))
        } catch {
            showToast(
                Loc.t(
                    "Translation needs the language pair installed: System Settings › General › Language & Region › Translation Languages."
                )
            )
        }
    }

    /// Adds a canvas after the current one, as one undo step, and shows it. False when the
    /// edit was turned away.
    @discardableResult
    func addCanvas(_ c: Canvas, actionName: String = Loc.t("New Canvas")) -> Bool {
        var target = c.id
        let added = commitDocument(actionName, focus: canvasID) { d in
            target = d.add([c], after: d.canvasOrder.firstIndex(of: canvasID))[0]
        }
        guard added != nil else { return false }
        switchCanvas(to: target)
        return true
    }

    // MARK: Data masking

    public var maskHits: [Masker.Hit] { Masker.scan(canvas, options: maskOptions) }

    /// Settings › Privacy & Data › Data masking (`MaskingSettings`, which a guarded
    /// provider reads at each request too).
    public var maskOptions: Masker.Options {
        MaskingSettings.options(bool: { prefs.bool($0) }, string: { prefs.string($0) })
    }

    /// A masked copy for export, Present or sharing, from the hits you kept.
    public func makeMaskedCopy(_ hits: [Masker.Hit]) {
        let copy = Masker.maskedCopy(canvas, hits: hits, id: store.model.makeCanvasID(), options: maskOptions)
        guard addCanvas(copy) else { return }
        showToast(Loc.n("Masked %lld item · new canvas", "Masked %lld items · new canvas", hits.count))
    }

    // MARK: Remove background (Vision)

    public func removeBackground(_ id: NodeID, replace: Bool) async {
        guard let asset = canvas.nodes[id]?.image?.asset, let data = store.model.assets[asset] else {
            showToast(Loc.t("This topic has no image"))
            return
        }
        do {
            let png = try await SubjectLift.removeBackground(data)
            let name = storeAsset(png, ext: "png")
            perform(replace ? Loc.t("Remove Background") : Loc.t("Add Cut-out")) { e in
                e.update(id) { n in
                    if replace {
                        n.image?.asset = name
                    } else {
                        n.attachments.append(AssetRef(asset: name, name: "Cut-out.png"))
                    }
                }
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    // MARK: Make a sticker (Image Playground)

    /// The pick lands on the topic, with its background removed.
    public func applySticker(_ png: Data, to id: NodeID) async {
        let cut = (try? await SubjectLift.removeBackground(png)) ?? png
        let name = storeAsset(cut, ext: "png")
        perform(Loc.t("Make Sticker")) { e in e.update(id) { $0.sticker = AssetRef(asset: name) } }
    }

    // MARK: Record to map (SpeechAnalyzer)

    /// The transcript becomes the root's note (one undo); key points arrive as ghosts, by
    /// themselves, so what was said isn't sent off the device whatever provider is chosen (D737).
    public func finishRecording(_ transcript: String) {
        let t = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let root = canvas.root
        perform(Loc.t("Record to Map")) { e in
            e.update(root) { n in
                let before = n.note?.text ?? ""
                n.note = Note(text: before.isEmpty ? t : before + "\n\n" + t)
            }
        }
        select(root)
        beginGhosts(
            .ideas, prompt: "Key points from this recording, as topics: \(t.prefix(4000))", anchor: root,
            origin: .byItself)
    }
}
