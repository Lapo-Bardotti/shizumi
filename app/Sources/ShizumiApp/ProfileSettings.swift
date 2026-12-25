import AVFoundation
import CoreTransferable
import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Settings > Profile: how the app treats the person, and a card with their name on it.
struct ProfileSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    @State private var name = ""
    @State private var city = ""
    @FocusState private var isEditingCity: Bool

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: Spacing.xxl + Spacing.s) {
                ProfileCardEditor()
                VStack(alignment: .leading, spacing: 0) {
                    item(L("Como prefere ser chamado")) {
                        TextField(
                            L("Como prefere ser chamado"), text: $name,
                            prompt: Text(L("Opcional")).foregroundStyle(.szSecondary)
                        ).labelsHidden()
                            .accessibilityIdentifier("settings-name")
                    }
                    line
                    item(L("Cidade para o clima")) {
                        TextField(
                            L("Cidade para o clima"), text: $city,
                            prompt: Text(L("Opcional")).foregroundStyle(.szSecondary)
                        ).labelsHidden()
                            .focused($isEditingCity)
                            .onSubmit(saveCity)
                        Text(L("O nome da cidade vai para o serviço Open-Meteo. Vazio, nada é enviado."))
                            .font(.szMeta)
                            .foregroundStyle(.szSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    line
                    item(L("Neste Mac desde")) {
                        Text(model.workspace.createdAt, format: .dateTime.day().month(.wide).year())
                            .foregroundStyle(.szSecondary)
                    }
                }
                .font(.szBody)
            }
            .padding(.horizontal, Spacing.xxl)
            .padding(.bottom, Spacing.xxl)
        }
        // The card's shadow and tilt reach past the edges.
        .scrollClipDisabled()
        .szSurface()
        .onAppear {
            name = model.workspace.treatmentName ?? ""
            city = model.workspace.city ?? ""
        }
        // The card follows the name as it is typed. The city waits for the end, or half a name would be looked up.
        .onChange(of: name) { _, new in model.updateWorkspace { $0.treatmentName = new.trimmedOrNil } }
        .onChange(of: isEditingCity) { _, editing in if !editing { saveCity() } }
        .onDisappear(perform: saveCity)
    }

    private func saveCity() { model.updateWorkspace { $0.city = city.trimmedOrNil } }

    private var line: some View {
        Rectangle().fill(palette.title.opacity(0.08)).frame(height: 1).padding(.vertical, Spacing.l)
    }

    private func item(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(title).fontWeight(.semibold).foregroundStyle(palette.title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The card, and what can be done with it: share, save as an image, and draw another.
private struct ProfileCardEditor: View {
    @Environment(AppModel.self) private var model
    @State private var art: CGImage?
    @State private var turn = 0.0
    @State private var tilt = CGSize.zero
    @State private var isSaving = false
    @ReducedMotion private var reduceMotion

    private var face: ProfileCardFace {
        ProfileCardFace(
            card: model.profileCard, name: model.workspace.treatmentName, since: model.workspace.createdAt, art: art)
    }

    var body: some View {
        VStack(spacing: Spacing.m) {
            face
                // One shadow for the card, not one for each thing drawn on it.
                .compositingGroup()
                .shadow(color: .black.opacity(0.28), radius: 18, y: 10)
                .rotation3DEffect(.degrees(tilt.width), axis: (0, 1, 0), perspective: 0.5)
                .rotation3DEffect(.degrees(tilt.height), axis: (1, 0, 0), perspective: 0.5)
                .rotation3DEffect(.degrees(turn), axis: (0, 1, 0), perspective: 0.5)
                .onContinuousHover { phase in
                    guard !reduceMotion else { return }
                    withAnimation(Motion.manipulation) {
                        guard case .active(let point) = phase else {
                            tilt = .zero
                            return
                        }
                        let size = ProfileCardFace.size
                        tilt = CGSize(
                            width: (point.x / size.width - 0.5) * 12, height: (0.5 - point.y / size.height) * 8)
                    }
                }
            HStack(spacing: Spacing.s) {
                ShareLink(
                    item: ProfileCardImage(face: face),
                    preview: SharePreview(L("Cartão do Shizumi"))
                ) {
                    Label(L("Compartilhar o cartão"), systemImage: "square.and.arrow.up")
                }
                .help(L("Compartilhar o cartão"))
                Button {
                    isSaving = true
                } label: {
                    Label(L("Salvar o cartão como imagem"), systemImage: "square.and.arrow.down")
                }
                .help(L("Salvar o cartão como imagem"))
                .accessibilityIdentifier("profile-card-save")
                Button {
                    Task { await shuffle() }
                } label: {
                    Label(L("Gerar outro cartão"), systemImage: "dice")
                }
                .help(L("Gerar outro cartão"))
                .accessibilityIdentifier("profile-card-shuffle")
            }
            .buttonStyle(SZIconButtonStyle())
        }
        .task { art = await Self.art(for: model.profileCard, in: model.home) }
        .fileExporter(
            isPresented: $isSaving, item: ProfileCardImage(face: face), contentTypes: [.png],
            defaultFilename: L("Cartão do Shizumi")
        ) { result in
            if case .failure(let error) = result { model.reportCardNotSaved(error) }
        }
    }

    /// Turns the card over and shows the new one on the way back; under Reduce Motion it only changes.
    private func shuffle() async {
        let new = model.profileCard.shuffled()
        let newArt = await Self.art(for: new, in: model.home)
        guard !reduceMotion else {
            (model.profileCard, art) = (new, newArt)
            return
        }
        withAnimation(.easeIn(duration: 0.16)) {
            turn = 90
        } completion: {
            (model.profileCard, art) = (new, newArt)
            turn = -90
            withAnimation(Motion.manipulation) { turn = 0 }
        }
    }

    /// One frame of the landscape. Nil without the videos, and the card keeps its gradient.
    private static func art(for card: ProfileCard, in home: HomeModel) async -> CGImage? {
        guard let url = home.url(of: card.clip) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 0, height: 1080)
        return try? await generator.image(at: .zero).image
    }
}

/// The card as drawn on screen and in the saved image.
struct ProfileCardFace: View, Sendable {
    static let size = CGSize(width: 256, height: 404)

    let card: ProfileCard
    let name: String?
    let since: Date
    let art: CGImage?

    var body: some View {
        let ink = card.ink.ink
        VStack(alignment: .leading, spacing: 0) {
            picture.frame(height: 226).clipShape(.rect(cornerRadius: 8))
            // Without a name the nickname takes its place; nothing is made up for it.
            Text(name ?? card.nickname)
                .font(.system(size: 28, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.top, Spacing.l)
            if name != nil {
                Text(card.nickname).font(.system(size: 13, weight: .medium, design: .monospaced))
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                stamp
                Spacer()
                Text(verbatim: "Shizumi")
                    .font(.brand(size: 13))
            }
        }
        .foregroundStyle(ink)
        .padding(Spacing.l)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(card.ink.paper, in: .rect(cornerRadius: 16))
        // The card keeps its own colours and sizes in any theme, as the saved image does.
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            L(
                "Cartão de {1}, neste Mac desde {2}", [name, card.nickname].compactMap { $0 }.joined(separator: ", "),
                since.formatted(date: .long, time: .omitted))
        )
    }

    private var picture: some View {
        GeometryReader { proxy in
            let wash = LinearGradient(colors: card.ink.wash, startPoint: .topLeading, endPoint: .bottomTrailing)
            if let art {
                let width = proxy.size.height * CGFloat(art.width) / CGFloat(art.height)
                Image(decorative: art, scale: 1)
                    .resizable()
                    .frame(width: width, height: proxy.size.height)
                    .offset(x: -(width - proxy.size.width) * card.focus)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                    .clipped()
                    .saturation(0)
                    .contrast(1.15)
                    .brightness(card.clip.light == .night ? 0.16 : 0.04)
                    .overlay(wash.blendMode(.color))
                    .overlay(wash.opacity(0.35).blendMode(.softLight))
            } else {
                wash
            }
        }
    }

    private var stamp: some View {
        HStack(spacing: 0) {
            Text(verbatim: "静み").font(.brand(size: 11, weight: .medium)).padding(.horizontal, 6)
            Canvas { context, size in
                for x in stride(from: -size.height, to: size.width, by: 3) {
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: size.height))
                    path.addLine(to: CGPoint(x: x + size.height, y: 0))
                    context.stroke(path, with: .foreground, lineWidth: 0.8)
                }
            }
            .frame(width: 14)
            // A canvas does not clip itself in the saved image.
            .clipped()
            .overlay { Rectangle().strokeBorder(lineWidth: 1) }
            Text(
                since.formatted(
                    .verbatim(
                        "\(day: .twoDigits)-\(month: .abbreviated)-\(year: .defaultDigits)",
                        locale: .current, timeZone: .current, calendar: .current)
                ).replacingOccurrences(of: ".", with: "").uppercased()
            )
            .padding(.horizontal, 6)
        }
        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
        .frame(height: 18)
        .clipShape(.rect(cornerRadius: 4))
        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(lineWidth: 1) }
    }
}

extension ProfileCard.Ink {
    fileprivate var paper: Color {
        switch self {
        case .mist: Color(hex: 0xEEF3F6)
        case .night: Color(hex: 0x162538)
        case .forest: Color(hex: 0xEDF2E6)
        case .dawn: Color(hex: 0xFBF1E4)
        case .clay: Color(hex: 0xF4E8E1)
        case .plum: Color(hex: 0x2B2238)
        }
    }

    /// At least 4.5:1 on its paper.
    fileprivate var ink: Color {
        switch self {
        case .mist: Color(hex: 0x2F5C80)
        case .night: Color(hex: 0xACBAF5)
        case .forest: Color(hex: 0x2F6B4F)
        case .dawn: Color(hex: 0xA8482A)
        case .clay: Color(hex: 0x8A3F3A)
        case .plum: Color(hex: 0xE3B7E0)
        }
    }

    fileprivate var wash: [Color] {
        switch self {
        case .mist: [Color(hex: 0x4F8FBF), Color(hex: 0x9CC7DA)]
        case .night: [Color(hex: 0x3A4FA8), Color(hex: 0x8C7BE0)]
        case .forest: [Color(hex: 0x2E8B62), Color(hex: 0x8FC7B0)]
        case .dawn: [Color(hex: 0xE5673A), Color(hex: 0xF2B45C)]
        case .clay: [Color(hex: 0xB8504A), Color(hex: 0xE0A08A)]
        case .plum: [Color(hex: 0x7B3FA0), Color(hex: 0xE07FB0)]
        }
    }
}

/// The card as a PNG, drawn only when it is shared or saved.
private struct ProfileCardImage: Transferable, Sendable {
    let face: ProfileCardFace

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { try await $0.png() }
            .suggestedFileName(L("Cartão do Shizumi.png"))
    }

    @MainActor
    private func png() throws -> Data { try face.png() }
}

extension ProfileCardFace {
    @MainActor
    func png() throws -> Data {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 4
        guard let image = renderer.cgImage,
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}
