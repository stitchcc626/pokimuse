import PokiCore
import SwiftUI

// The home page and the way from it into the conversation (ESP-376, and the owner's home of
// 2026-11-12: no large bear, Poki's picture at the top as in the conversation). The chat page
// (`ChatView`) owns the state and puts these pieces together: `HomePage` under the top bar and
// `ChatTopBar` in it, the same on both pages.

// MARK: Timing

/// The change from the home page to the conversation, counted from Send: Poki's picture rises into
/// the top bar and the greeting rises under it, fading, both on one animation (`flight`, 0.35 s); the
/// suggestion cards fade and sink 14 points in 180 ms, the light takes from 60 to 510 ms to sink to the bottom
/// edge, the new-conversation button turns up on 300 to 480 ms, and your words rise out of the message
/// field on their own spring (response 0.45, damping 0.85). Every piece is driven by the
/// one fact "the conversation has begun", so the change can be turned round at any moment. With
/// Reduce Motion the page cross-fades in 200 ms.
enum HomeMotion {
    /// The side kept for the bar's middle placeholder on the home page (the conversation uses
    /// `chatAvatar`); the round buttons beside it are `button` points.
    static let avatar: CGFloat = 56
    /// The side of Poki's picture in the conversation's top bar: smaller than the home page's so the
    /// bar takes less height from the transcript above the messages.
    static let chatAvatar: CGFloat = 36
    /// Spacing between the conversation bar's picture and name pill.
    static let chatHeadSpacing: CGFloat = 4
    /// Height of the name pill in the conversation bar.
    static let chatPillHeight: CGFloat = 20
    /// Total vertical padding around the top bar (2 above, 4 below).
    static let topBarPadding: CGFloat = 6
    /// Unscaled height of the conversation top bar. `ChatView` uses it as the transcript's top inset
    /// until the bar reports its measured height.
    static let chatTopBarHeight: CGFloat = chatAvatar + chatHeadSpacing + chatPillHeight + topBarPadding
    /// The side of Poki's picture over the greeting on the home page (board 头像位置 丙), 16 points
    /// above the greeting.
    static let homeAvatar: CGFloat = 80
    static let button: CGFloat = 48
    private static let fade = Animation.easeInOut(duration: 0.2)
    /// `-pokiSlow 4` plays the whole change four times slower, for a slow-motion recording of it.
    static let slow = max(1, UserDefaults.standard.double(forKey: "pokiSlow"))
    /// Every animation of the change goes through here, delays included.
    static func paced(_ animation: Animation) -> Animation { slow > 1 ? animation.speed(1 / slow) : animation }

    /// Poki's picture and the greeting under it go together, on one animation: up into the top bar
    /// as the conversation begins, the greeting fading as it rises, and back down for a new one.
    static func flight(_ reduce: Bool) -> Animation { paced(reduce ? fade : .smooth(duration: 0.35)) }
    /// The message field taking the home page up, or letting it down: the greeting and Poki's picture
    /// over it move on this one animation.
    static let lift = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500, initialVelocity: 0)

    static func ground(_ reduce: Bool) -> Animation { paced(reduce ? fade : .easeInOut(duration: 0.45).delay(0.06)) }
    static func pills(_ home: Bool, _ reduce: Bool) -> Animation {
        paced(reduce ? fade : home ? .easeOut(duration: 0.25).delay(0.3) : .easeIn(duration: 0.18))
    }
    /// The new-conversation button, once the conversation has begun.
    static func landing(_ home: Bool, _ reduce: Bool) -> Animation {
        paced(reduce ? fade : home ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18).delay(0.3))
    }
}

/// The portrait and both of its anchors must use the same scale during the home-to-chat flight.
struct HomeSizes: DynamicProperty {
    @ScaledMetric(relativeTo: .body) private var factor = 1.0
    private var scale: CGFloat { min(1.2, max(0.9, factor)) }
    var avatar: CGFloat { HomeMotion.avatar * scale }
    var chatAvatar: CGFloat { HomeMotion.chatAvatar * scale }
    var homeAvatar: CGFloat { HomeMotion.homeAvatar * scale }
    var button: CGFloat { max(44, HomeMotion.button * scale) }
}

// MARK: Poki's picture

/// The approved Clear Sky Companion artwork (`hero-poki.png`, copied byte-for-byte from the design
/// package). A circular crop on a pale-brand ground; the old model bear stays as a fallback for
/// hosts whose resource catalogue has not been regenerated yet.
struct ClearSkyHero: View {
    var side: CGFloat
    var body: some View {
        if let artwork = UIImage(named: "hero-poki") {
            Image(uiImage: artwork)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: side, height: side)
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            PokiPortrait(mood: .ready, side: side)
        }
    }
}

/// Poki's round picture: the bear for its state, on a pale blue ground. Every state is played by the
/// three-dimensional bear (`PokiMood.act`), which takes up each state's stance from where it is, reacts
/// when a task is done or goes wrong, and says hi to a tap (`ModelBear`). The flat faces, which blink and
/// hop when the state changes (`BlinkingFace`), stand in only until the model is drawn, or where it
/// cannot be.
struct PokiPortrait: View {
    var mood: PokiMood
    var side: CGFloat = HomeMotion.avatar
    /// Counts the taps on the picture.
    var pokes = 0

    var body: some View {
        #if DEBUG
        // `-pokiMoodCycle ready,done,ready,tripped` shows those states in turn, four seconds each, to
        // watch the bear change between them.
        if let cycle = Self.cycle {
            TimelineView(.periodic(from: .now, by: 4)) { context in
                portrait(cycle[Int(context.date.timeIntervalSinceReferenceDate / 4) % cycle.count])
            }
        } else {
            portrait(mood)
        }
        #else
        portrait(mood)
        #endif
    }

    #if DEBUG
    private static let cycle: [PokiMood]? = UserDefaults.standard.string(forKey: "pokiMoodCycle")
        .map { $0.split(separator: ",").compactMap { PokiMood(rawValue: String($0)) } }.flatMap { $0.isEmpty ? nil : $0 }
    #endif

    private func portrait(_ mood: PokiMood) -> some View {
        ZStack {
            Circle().fill(Tint.portrait)
            // The board's bear is 50 points in the 56-point circle, 6 points down, so the circle
            // cuts it at the chest.
            ModelBear(act: mood.act, side: side * 50 / 56, pokes: pokes) {
                BlinkingFace(mood: mood, side: side * 50 / 56)
            }
            .frame(width: side * 50 / 56, height: side * 50 / 56)
            .offset(y: side * 3 / 56)
        }
        .frame(width: side, height: side)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }
}

/// Poki's picture as it shows on a page: its round pale blue ground with a soft blue shadow, and no
/// white ring around it (boards 定稿 07 and 头像位置 丙 drew one; the owner had it taken off). It is
/// drawn at the home page's 80 points and scaled, so one picture, and one three-dimensional bear, goes
/// from the home page to the top of the chat without being made again.
struct PokiPicture: View {
    var mood: PokiMood
    var side: CGFloat
    /// Counts the taps on Poki, for the bear to answer.
    var pokes = 0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ClearSkyHero(side: HomeMotion.homeAvatar)
            .scaleEffect(side / HomeMotion.homeAvatar)
            .frame(width: side, height: side)
            .shadow(color: dark ? Color(hex: 0x3C8DFF).opacity(0.35) : Color(hex: 0x0177FD).opacity(0.18), radius: dark ? 8 : 7, y: 4)
    }
}

/// The two places Poki's picture sits: over the greeting on the home page, and at the top of the chat.
enum PicturePlace: Hashable { case home, top }

struct PicturePlaceKey: PreferenceKey {
    static let defaultValue: [PicturePlace: Anchor<CGRect>] = [:]
    static func reduce(value: inout [PicturePlace: Anchor<CGRect>], nextValue: () -> [PicturePlace: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Marks where Poki's picture sits on this page; the chat draws the one picture there (`PokiFlight`).
    func picturePlace(_ place: PicturePlace) -> some View {
        anchorPreference(key: PicturePlaceKey.self, value: .bounds) { [place: $0] }
    }
}

/// The one picture of Poki, over the greeting on the home page at 80 points and at the top of the
/// chat at 56. Sending the first message moves it up and makes it smaller, with the greeting rising
/// under it on the same animation (`HomeMotion.flight`), and a new conversation brings both back;
/// with Reduce Motion it is just there. While the message field takes the home page up, the picture
/// moves with the greeting on the page's own animation. It is one view all the way, and the bear in it
/// is drawn at one size, so nothing is made again on the way.
struct PokiFlight: View {
    var sizes = HomeSizes()
    var status: PokiStatus
    var home: Bool
    var writing = false
    var places: [PicturePlace: CGRect]
    var pokes: Int
    var tap: () -> Void
    var openModel: () -> Void = {}
    var openCustomization: (() -> Void)? = nil
    /// How far the picture rises from over the greeting to the top bar, for the greeting to rise with it.
    var travel: (CGFloat) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = home ? sizes.homeAvatar : sizes.chatAvatar
        if let place = places[home ? .home : .top] {
            PokiPicture(mood: status.mood, side: side, pokes: pokes)
                .accessibilityHidden(true)
                .overlay {
                    if home {
                        PokiMenu(openModel: openModel, tapped: tap, openCustomization: openCustomization,
                                 anchor: .below(),
                                 accessibilityLabel: "Poki, " + PokiStatusCopy.word(status),
                                 accessibilityIdentifier: "home.poki") {
                            Color.clear.frame(width: side, height: side).contentShape(.circle)
                        }
                        // The one-time hint that the picture opens the menu, on a view of its own so the
                        // picture and its bear are never made again when it comes and goes.
                        .background {
                            if !writing, PokiMenuTip.isConfigured { Color.clear.popoverTip(PokiMenuTip(), arrowEdge: .top) }
                        }
                    } else if let openCustomization {
                        Button {
                            tap()
                            openCustomization()
                        } label: {
                            Color.clear.frame(width: side, height: side).contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Customize Poki"))
                        .accessibilityIdentifier("chat.header.avatar")
                    }
                }
                .position(x: place.midX, y: place.midY)
                // The greeting's own animations, so the two move as one. A place that moves for any other
                // reason (the keyboard) moves in that change's animation, as the greeting does.
                .animation(reduceMotion ? nil : HomeMotion.lift, value: writing)
                .animation(reduceMotion ? nil : HomeMotion.flight(false), value: home)
                .onChange(of: rise, initial: true) { if home, let rise { travel(rise) } }
        }
    }

    private var rise: CGFloat? {
        guard let from = places[.home], let to = places[.top] else { return nil }
        return from.midY - to.midY
    }
}

/// The middle of the chat's top bar (board 定稿 07): the place for Poki's picture, which the chat
/// draws there (`PokiFlight`), and under it Poki's name on a capsule of glass. Where Poki stands shows
/// in the picture's face; the word for it is at the top of Poki's card and in what VoiceOver reads.
/// On the home page the picture is over the greeting and the bar's middle is empty.
struct PokiHead: View {
    var sizes = HomeSizes()
    var status: PokiStatus
    var home: Bool
    /// Settings › Models, for the menu's Add Model.
    var openModel: () -> Void = {}
    /// A tap on the pill: the bear says hi while the menu opens.
    var openDetails: () -> Void = {}
    var openCustomization: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// On the home page the new bar draws its own brand avatar; this legacy anchor stays available
    /// for direct hosts. In a conversation, the picture flown by `PokiFlight` sits beside a two-line
    /// identity block (name over coloured status), as in the approved app-chat prototype.
    var body: some View {
        if home {
            VStack(spacing: 6) {
                Color.clear.frame(width: sizes.avatar, height: sizes.avatar).picturePlace(.top)
                Color.clear.frame(minHeight: 24)
            }
        } else {
            HStack(spacing: 8) {
                Color.clear.frame(width: sizes.chatAvatar, height: sizes.chatAvatar).picturePlace(.top)
                PokiMenu(openModel: openModel, tapped: openDetails, openCustomization: openCustomization,
                         anchor: .below(spacing: 6),
                         accessibilityLabel: "PokiMuse, " + PokiStatusCopy.word(status),
                         accessibilityIdentifier: "chat.header.details") {
                    HStack(spacing: 5) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: "Poki")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(PokiTheme.ink)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Circle().fill(statusTint).frame(width: 5, height: 5)
                                Text(verbatim: statusWord)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(statusTint == PokiTheme.green ? PokiTheme.ink3 : statusTint)
                                    .lineLimit(1)
                            }
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(PokiTheme.ink3)
                    }
                    .padding(.vertical, 2)
                }
            }
            .frame(height: 44)
        }
    }

    private var statusWord: String {
        switch status.mood {
        case .ready, .done: ModeCopy.text(en: "Online", zhHans: "在线", zhHant: "在線")
        default: PokiStatusCopy.word(status)
        }
    }

    private var statusTint: Color {
        switch status.mood {
        case .ready, .done: PokiTheme.green
        case .needsYou, .yourTurn: PokiTheme.amber
        case .tripped, .cantReach: PokiTheme.red
        default: PokiTheme.brand
        }
    }
}

// MARK: Top bar

/// Shared geometry for the controls and the identity anchor. The home and conversation bars share
/// the same 44 pt hit target, 8 pt gap and 96 pt two-control group; the centre helpers remain for
/// the narrow-width arithmetic tests and any future symmetric host.
enum ChatTopBarLayout {
    static let controlSide: CGFloat = PokiTheme.hitTarget
    static let controlGap: CGFloat = 8
    static let edgeInset: CGFloat = 16
    static let rightControlsWidth: CGFloat = controlSide * 2 + controlGap

    static func centerInset(home: Bool) -> CGFloat {
        home ? HomeMotion.button + 12 : rightControlsWidth
    }

    static func centerWidth(totalWidth: CGFloat, home: Bool) -> CGFloat {
        max(0, totalWidth - edgeInset * 2 - centerInset(home: home) * 2)
    }
}

/// Clear Sky Companion top bar. Home: brand avatar + "Poki · Online" capsule on the left, conversation
/// and settings round surface controls on the right. Conversation: thread icon, small avatar with
/// name and coloured status, and settings. Under both sits the permanent HomeModePicker segmented
/// bar, so mode is visible on every page and is included in the reported bar height.
struct ChatTopBar: View {
    var sizes = HomeSizes()
    var status: PokiStatus
    var home: Bool
    var busy: Bool
    var openThreads: (() -> Void)?
    var newConversation: () -> Void
    var openDetails: () -> Void
    var openModel: () -> Void = {}
    var openCustomization: (() -> Void)? = nil
    var contextSummary: String? = nil
    var openContext: (() -> Void)? = nil
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openPokiSettings) private var openSettings
    @State private var homeTaps = 0
    /// View density remains reachable from the settings gear's long-press menu, alongside New Chat
    /// and context usage; the visual bar itself keeps only the approved conversations/settings icons.
    @AppStorage(ChatViewDensity.storageKey) private var densityRaw = ChatViewDensity.defaultValue.rawValue

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if home { homeRow } else { conversationRow }
            }
            .frame(maxWidth: .infinity)
            HomeModePicker()
                .padding(.top, 6)
        }
        .padding(.horizontal, ChatTopBarLayout.edgeInset)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .frame(maxWidth: 720)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            onHeightChange(height)
        }
    }

    private var homeRow: some View {
        HStack(spacing: ChatTopBarLayout.controlGap) {
            PokiMenu(openModel: openModel, tapped: { homeTaps += 1; openDetails() },
                     openCustomization: openCustomization, anchor: .below(spacing: 6),
                     accessibilityLabel: "PokiMuse, " + PokiStatusCopy.word(status),
                     accessibilityIdentifier: "home.poki") {
                HStack(spacing: 8) {
                    ClearSkyHero(side: 40)
                    HStack(spacing: 5) {
                        Text(verbatim: "Poki")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(PokiTheme.ink)
                        Circle().fill(PokiTheme.ink3.opacity(0.55)).frame(width: 3, height: 3)
                        Text(verbatim: homeStatusWord)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(PokiTheme.ink3)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(PokiTheme.surface.opacity(0.92), in: Capsule())
                    .overlay(Capsule().strokeBorder(PokiTheme.line, lineWidth: 1).allowsHitTesting(false))
                    .shadow(color: PokiTheme.cardShadow, radius: 8, x: 0, y: 2)
                }
            }
            .accessibilityShowsLargeContentViewer { Text(verbatim: "PokiMuse") }
            .sensoryFeedback(.impact(weight: .light), trigger: homeTaps)

            Spacer(minLength: 6)
            if let openThreads {
                roundControl("sidebar.left", label: "Conversations", identifier: "chat.threads", action: openThreads)
            }
            roundControl("gearshape", label: "Settings", identifier: "home.settings") { openSettings?() }
                .contextMenu { secondaryActions }
        }
        .frame(minHeight: ChatTopBarLayout.controlSide)
    }

    private var conversationRow: some View {
        HStack(spacing: 6) {
            if let openThreads {
                plainControl("sidebar.left", label: "Conversations", identifier: "chat.threads", action: openThreads)
            }
            PokiHead(status: status, home: false, openModel: openModel, openDetails: openDetails,
                     openCustomization: openCustomization)
            Spacer(minLength: 8)
            plainControl("gearshape", label: "Settings", identifier: "home.settings") { openSettings?() }
                .contextMenu { secondaryActions }
        }
        .frame(minHeight: ChatTopBarLayout.controlSide)
    }

    /// Kept from Quick Actions without adding a third visible button to the redesigned bar.
    @ViewBuilder private var secondaryActions: some View {
        Button {
            if home { homeTaps += 1 }
            newConversation()
        } label: {
            Label("New Conversation", systemImage: "square.and.pencil")
        }
        .disabled(busy)
        .accessibilityIdentifier("home.newChat")

        if let openContext, let contextSummary {
            Button(action: openContext) {
                Label {
                    Text(verbatim: contextSummary)
                } icon: {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                }
            }
            .accessibilityIdentifier("home.contextUsage")
        }

        Menu {
            ForEach(ChatViewDensity.allCases) { density in
                Button {
                    densityRaw = density.rawValue
                } label: {
                    Label {
                        Text(verbatim: density.title)
                    } icon: {
                        Image(systemName: densityRaw == density.rawValue ? "checkmark" : density.symbol)
                    }
                }
                .accessibilityIdentifier("home.viewDensity.\(density.rawValue)")
            }
        } label: {
            Label {
                Text(verbatim: ModeCopy.text(en: "View", zhHans: "视图", zhHant: "檢視"))
            } icon: {
                Image(systemName: "rectangle.compress.vertical")
            }
        }
        .accessibilityIdentifier("home.viewMenu")
    }

    private var homeStatusWord: String {
        switch status.mood {
        case .ready, .done: ModeCopy.text(en: "Online", zhHans: "在线", zhHant: "在線")
        default: PokiStatusCopy.word(status)
        }
    }

    private func roundControl(_ symbol: String, label: LocalizedStringKey, identifier: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(PokiTheme.ink)
                .frame(width: ChatTopBarLayout.controlSide, height: ChatTopBarLayout.controlSide)
                .background(PokiTheme.surface.opacity(0.96), in: Circle())
                .overlay(Circle().strokeBorder(PokiTheme.line, lineWidth: 1).allowsHitTesting(false))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pokiShadow(.card, cornerRadius: ChatTopBarLayout.controlSide / 2)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
        .accessibilityShowsLargeContentViewer {
            Label(label, systemImage: symbol)
        }
    }

    private func plainControl(_ symbol: String, label: LocalizedStringKey, identifier: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(PokiTheme.ink)
                .frame(width: ChatTopBarLayout.controlSide, height: ChatTopBarLayout.controlSide)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
        .accessibilityShowsLargeContentViewer {
            Label(label, systemImage: symbol)
        }
    }
}

// MARK: Home page

/// The default quick actions, until the owner's own take their place (`HomeShortcuts`): each an app
/// and what to do in it, the shape every pill on the home page has.
@MainActor
enum HomeIdea {
    private static func idea(_ app: String, _ text: String) -> HomeShortcut? {
        guard let capsule = AppCapsule.catalog.first(where: { $0.names.contains(app) }), let shown = ShortcutApp.named(capsule.id) else { return nil }
        return HomeShortcut(key: HomeShortcuts.normalize(text), app: shown.id, appName: shown.name, text: text,
                            prompt: CapsuleText.prefill(app: shown.name, sentence: text))
    }
    /// An app by its bundle ID, the action its pill shows and the whole request a tap puts in the field.
    private static func idea(app: String, _ text: String, prompt: String) -> HomeShortcut? {
        guard let shown = ShortcutApp.named(app) else { return nil }
        return HomeShortcut(key: HomeShortcuts.normalize(prompt), app: shown.id, appName: shown.name, text: text, prompt: prompt)
    }

    static var examples: [HomeShortcut] { examples(for: .current) }

    /// The fixed key keeps Forget stable across language changes. The carried mark also appears
    /// when GitHub is not installed, so the task can explain how to install it.
    static var star: HomeShortcut {
        HomeShortcut(key: "starpokiongithub", app: "", appName: "GitHub", text: AppLocalization.text(LocalizedStringResource("Star Poki")),
                     prompt: AppLocalization.text(LocalizedStringResource("Open the GitHub app on this iPhone, go to the JosssphZhou/poki repository, and star it. If the app is not installed, stop and ask me to install it from the App Store. Do not use a browser. If I am not signed in, stop on the login screen and let me sign in myself. If I have already starred the repository, tell me and leave it starred.")), icon: "github")
    }

    static func examples(for language: AppLanguage) -> [HomeShortcut] {
        language == .simplifiedChinese ? simplifiedChinese : english
    }

    private static var english: [HomeShortcut] {
        [idea("Calendar", copy("Plan today’s schedule", "整理今天的日程", "整理今天的行程")),
         idea("Notes", copy("Summarize this document", "总结这份文档", "總結這份文件")),
         idea("Photos", copy("Find a fitting image", "找一张合适的配图", "找一張合適的配圖")),
         idea("Uber Eats", copy("Order my usual lunch", "订一份常吃的午餐", "訂一份常吃的午餐")),
         idea("Starbucks", copy("Order my usual coffee", "点一杯常喝的咖啡", "點一杯常喝的咖啡")),
         idea("Instagram", copy("Post today’s photo", "发一张今天的照片", "發佈今天的照片"))].compactMap { $0 }
    }

    private static func copy(_ en: String, _ zhHans: String, _ zhHant: String) -> String {
        ModeCopy.text(en: en, zhHans: zhHans, zhHant: zhHant)
    }

    /// The apps people in mainland China use every day, written in Chinese rather than translated from
    /// the English set. A tap only fills the field and the caret lands at the end, so a request that
    /// needs a contact, a topic, a product or a place ends where that goes, for the owner to finish.
    private static var simplifiedChinese: [HomeShortcut] {
        [idea("Calendar", copy("Plan today’s schedule", "整理今天的日程", "整理今天的行程")),
         idea("Notes", copy("Summarize this document", "总结这份文档", "總結這份文件")),
         idea("Photos", copy("Find a fitting image", "找一张合适的配图", "找一張合適的配圖")),
         idea("Uber Eats", copy("Order my usual lunch", "订一份常吃的午餐", "訂一份常吃的午餐")),
         idea(app: "com.xunmeng.pinduoduo", AppLocalization.text(LocalizedStringResource("Check orders")),
              prompt: AppLocalization.text(LocalizedStringResource("Open Pinduoduo and check my order status"))),
         idea(app: "com.xingin.discover", AppLocalization.text(LocalizedStringResource("Search guides")),
              prompt: AppLocalization.text(LocalizedStringResource("Search Xiaohongshu for guides: "))),
         idea(app: "com.taobao.fleamarket", AppLocalization.text(LocalizedStringResource("View my listings")),
              prompt: AppLocalization.text(LocalizedStringResource("Open Xianyu and check for new messages on my listings"))),
         idea(app: "com.360buy.jdmobile", AppLocalization.text(LocalizedStringResource("Check prices")),
              prompt: AppLocalization.text(LocalizedStringResource("Check the price on JD: "))),
         idea(app: "com.baidu.map", AppLocalization.text(LocalizedStringResource("Navigate home")),
              prompt: AppLocalization.text(LocalizedStringResource("Open Baidu Maps and navigate home"))),
         idea(app: "com.autonavi.amap", AppLocalization.text(LocalizedStringResource("Check routes")),
              prompt: AppLocalization.text(LocalizedStringResource("Open Amap and check the route to ")))].compactMap { $0 }
    }
}

/// The home page's greeting (ESP-474): a hello for the time of day, as a chat app greets you (morning
/// from 5, afternoon from 11, evening from 18, late from 23), and what Poki should do under it.
enum HomeGreeting {
    /// The two lines as VoiceOver reads them: the hello and the question, as one sentence.
    static func spoken(at date: Date = .now) -> String {
        let first = hello(at: date)
        return first + (first.hasSuffix("，") ? "" : " ") + ask
    }

    static func hello(at date: Date = .now, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<11: AppLocalization.text(LocalizedStringResource("Good morning."))
        case 11..<18: AppLocalization.text(LocalizedStringResource("Good afternoon."))
        case 18..<23: AppLocalization.text(LocalizedStringResource("Good evening."))
        default: AppLocalization.text(LocalizedStringResource("Up late."))
        }
    }

    /// The line under the hello, the same at any hour.
    static var ask: String { AppLocalization.text(LocalizedStringResource("What should Poki do?")) }
}

/// The greeting as the home page draws it, for the time `date` falls in: the hello in ink and the
/// question in grey under it, centred under Poki's picture. Allo Rounded Bold 28, prominent text as
/// the conversations' "Poki" title is (the owner, Nov 20 2026: it was the system font), tracked in a
/// little, with no space between the lines.
struct HomeGreetingView: View {
    var date: Date
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 30

    var body: some View {
        // Clear Sky Companion: one ink colour for both lines, a centred 30 pt rounded title.
        VStack(spacing: 1) {
            Text(verbatim: HomeGreeting.hello(at: date))
            Text(verbatim: HomeGreeting.ask)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(PokiTheme.ink)
        .font(.system(size: size, weight: .bold))
        .tracking(-0.3 * size / 30)
        .multilineTextAlignment(.center)
        // Read as one sentence: in Chinese the hello's comma runs on into the question.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: HomeGreeting.spoken(at: date)))
        .accessibilityAddTraits(.isHeader)
    }
}

/// The home page, before your first message (board 定稿 01): under Poki's picture at the top, two
/// lines of greeting a little above the middle, and things you could ask as a fixed 2 × 2 grid of
/// suggestion cards over the message field. A card fills the message field; nothing is sent until
/// you send it.
enum HomePageLayout {
    /// Clear Sky Companion uses one document-flow home at every height: the old fixed overlay is
    /// gone, so mode controls, greeting, hero and suggestions cannot overlap on a short phone.
    static let heroSide: CGFloat = 164
    static let compactHeroSide: CGFloat = 128
    static let suggestionLimit = 4
    static let suggestionSpacing: CGFloat = 10
    static let suggestionHorizontalPadding: CGFloat = 20
    static let suggestionMaxWidth: CGFloat = 560

    static func visibleSuggestions(from shortcuts: [HomeShortcut]) -> [HomeShortcut] {
        Array(shortcuts.prefix(suggestionLimit))
    }

    static func columnCount(for typeSize: DynamicTypeSize) -> Int {
        typeSize.isAccessibilitySize ? 1 : 2
    }
}

struct HomePage<Footer: View>: View {
    var sizes = HomeSizes()
    var home: Bool
    /// Suggestions yield their space while the message field has focus.
    var writing = false
    /// How far Poki's picture rises into the top bar as the conversation begins: the greeting rises with it.
    var rise: CGFloat = 0
    var sessionStore: SessionStore = .shared
    var shortcutStore: HomeShortcutStore = .shared
    var pick: (String) -> Void
    @ViewBuilder var footer: () -> Footer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.pokiGlassDeferred) private var glassDeferred
    /// Picked as the page comes in, so it does not change while you look at it.
    @State private var greetedAt = Date.now
    /// The card whose menu is open, and where it is on the screen: no card is tapped under it.
    @State private var held: HeldShortcut?
    /// The card whose Edit popup is open.
    @State private var editing: HomeShortcut?
    /// Edit was picked from the menu: its popup opens once the menu has gone.
    @State private var editNext: HomeShortcut?
    /// The Edit popup's sentence has the keyboard: the suggestions yield their space, as they do to the
    /// message field's, which rises over that keyboard too.
    @State private var editorTyping = false
    /// The page's place on the screen, for the menu's anchor.
    @State private var page = CGRect.zero
    /// Counts the long presses, for a tap in the hand.
    @State private var holds = 0

    var body: some View {
        GeometryReader { geometry in
            // Clear Sky Companion: one flowing page. The short SE layout is no longer an overlay
            // fallback, so every size gets the same hierarchy and nothing can sit on the mode controls.
            let compact = typeSize.isAccessibilitySize || verticalSizeClass == .compact || geometry.size.height < 520
            ScrollView {
                content(height: geometry.size.height, compact: compact)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        // Keep the page's height independent of the keyboard: the composer rises over it, while
        // opening/closing the keyboard must not swap the home between overlay and flow mid-animation.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .task(id: "\(sessionStore.sessions.count)|\(AppLocalization.language)|\(glassDeferred)") {
            guard !glassDeferred else { return }
            shortcutStore.refreshInBackground(sessions: sessionStore.sessions, routines: { RoutineStore.shared.routines })
        }
        // The owner's habits and the recent tape, on this iPhone (at most every half hour).
        .task(id: glassDeferred) {
            guard !glassDeferred else { return }
            await SensesSuggestions.shared.refresh()
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { page = $0 }
        // The menu, over the pill (the owner: it opened under the pill, on the message field). The
        // system's context menu chooses its own side and took the lower one, so the menu is a popover,
        // which takes the side it is given, stays on the screen and points at the pill. The arrow is on
        // the popover's bottom edge, so the popover is over the pill (seen on iOS 27: `.top` put it under).
        .popover(item: $held, attachmentAnchor: .rect(.rect(menuAnchor)), arrowEdge: .bottom) { held in
            ShortcutMenu(edit: { editNext = held.shortcut; self.held = nil },
                         forget: { self.held = nil; shortcutStore.forget(held.shortcut) })
                // One presentation at a time: the popup waits for the menu to go.
                .onDisappear { if let next = editNext { editNext = nil; edit(next) } }
        }
        .fullScreenCover(item: $editing) { shortcut in
            ShortcutEditor(shortcut: shortcut, typing: { editorTyping = $0 }) { sentence, app in
                shortcutStore.edit(shortcut, sentence: sentence, app: app)
            }
        }
        .onChange(of: editing) { _, open in if open == nil { editorTyping = false } }
        .sensoryFeedback(.impact(weight: .medium), trigger: holds)
    }

    private func content(height: CGFloat, compact: Bool) -> some View {
        let showPills = !writing && !editorTyping
        let heroSide = compact ? HomePageLayout.compactHeroSide : HomePageLayout.heroSide
        return VStack(spacing: 0) {
            Spacer(minLength: compact ? 14 : 22)
            VStack(spacing: 0) {
                HomeGreetingView(date: greetedAt)
                    .accessibilityIdentifier("home.greeting")
                // The approved app home pairs the headline with a 164 pt round hero. Poki is drawn by
                // the existing model bear; the portrait is static here and carries the elevation token.
                ClearSkyHero(side: heroSide)
                    .overlay { Circle().strokeBorder(PokiTheme.brandLine.opacity(0.85), lineWidth: 1).allowsHitTesting(false) }
                    .pokiShadow(.elevated, cornerRadius: heroSide / 2)
                    .padding(.top, compact ? 16 : 22)
                    .accessibilityHidden(true)
                footer().padding(.top, 12)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .opacity(home ? 1 : 0)
            .offset(y: home || reduceMotion ? 0 : -rise)
            .animation(HomeMotion.flight(reduceMotion), value: home)
            .onChange(of: home) { _, shown in if shown { greetedAt = .now } }

            Spacer(minLength: compact ? 20 : 24)
            if showPills {
                suggestions()
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)).combined(with: .offset(y: 10)))
                    .allowsHitTesting(home)
            }
            Spacer(minLength: compact ? 18 : 24)
        }
        .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
    }

    /// The first four current suggestions as a fixed grid: two columns of cards, with one column at
    /// accessibility text sizes so the words keep their room. The grid stands still; no card scrolls
    /// on its own. Suggestions that are empty leave the same empty space as before.
    private func suggestions() -> some View {
        let ideas = HomePageLayout.visibleSuggestions(from: shortcutStore.shortcuts)
        return Group {
            if ideas.isEmpty {
                Color.clear.frame(height: 0)
            } else {
                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: HomePageLayout.suggestionSpacing) {
                    ForEach(ideas) { idea in shortcut(idea) }
                }
            }
        }
        .padding(.top, 2)
        .padding(.horizontal, HomePageLayout.suggestionHorizontalPadding)
        .frame(maxWidth: HomePageLayout.suggestionMaxWidth)
        .logStartupAppearance(.suggestions)
        .opacity(home ? 1 : 0)
        .offset(y: home || reduceMotion ? 0 : 14)
        .allowsHitTesting(home && !writing && !editorTyping)
        .accessibilityHidden(!home || writing || editorTyping)
        .animation(HomeMotion.pills(home, reduceMotion), value: home)
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: HomePageLayout.suggestionSpacing, alignment: .top),
              count: HomePageLayout.columnCount(for: typeSize))
    }

    /// The pressed card's frame, in the page's own points, for the menu's arrow.
    private var menuAnchor: CGRect {
        guard let frame = held?.frame else { return .zero }
        let seen = frame.intersection(page.insetBy(dx: 16, dy: 0))
        return (seen.isNull ? frame : seen).offsetBy(dx: -page.minX, dy: -page.minY)
    }

    /// The Edit popup comes without the cover's slide; its card fades in itself (`ShortcutEditor`).
    private func edit(_ shortcut: HomeShortcut) {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { editing = shortcut }
    }

    private func shortcut(_ idea: HomeShortcut) -> some View {
        ShortcutCard(idea: idea, locked: busy, pick: { pick(idea.prompt) },
                     hold: { frame in
                         guard home, !busy else { return }
                         holds += 1
                         held = HeldShortcut(shortcut: idea, frame: frame)
                     },
                     edit: { edit(idea) }, forget: { shortcutStore.forget(idea) })
    }

    /// A card's menu or its Edit popup is open, or about to: no card is tapped.
    private var busy: Bool { held != nil || editing != nil || editNext != nil }
}

/// A card under a long press: the quick action, and where its card is on the screen.
private struct HeldShortcut: Identifiable {
    var shortcut: HomeShortcut
    var frame: CGRect
    var id: String { shortcut.id }
}

/// One suggestion in the Clear Sky Companion 2 × 2 grid: a brand-soft 30 pt icon tile over a
/// 15 pt semibold label. The task still carries its app and prompt underneath; the visible surface
/// follows the approved prototype instead of showing third-party app artwork. Tap fills the field;
/// long press keeps Edit / Forget, and the measured frame remains the menu's arrow anchor.
private struct ShortcutCard: View {
    var idea: HomeShortcut
    /// A menu or the Edit popup is open: the finger lifting after the long press is not a tap.
    var locked: Bool
    var pick: () -> Void
    /// A long press, with the card's frame on the screen.
    var hold: (CGRect) -> Void
    var edit: () -> Void
    var forget: () -> Void
    @State private var place = ScreenPlace.Probe()
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var badgeSide = 30.0
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 15.0

    var body: some View {
        Button { if !locked { pick() } } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(PokiTheme.brandSoft)
                    Image(systemName: symbolName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(PokiTheme.brandInk)
                }
                .frame(width: min(30, badgeSide), height: min(30, badgeSide))
                .accessibilityHidden(true)
                Text(verbatim: idea.text)
                    .font(.system(size: labelSize, weight: .semibold))
                    .foregroundStyle(PokiTheme.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? 5 : 2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .contentShape(.rect)
        }
        .buttonStyle(ShortcutCardButtonStyle(reduceMotion: reduceMotion))
        .background(ScreenPlace(probe: place))
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in hold(place.frame) })
        .accessibilityLabel(Text(verbatim: idea.text))
        .accessibilityHint(Text("Puts this in the message field"))
        // What the menu offers, for VoiceOver, which has no long press.
        .accessibilityAction(named: Text("Edit"), edit)
        .accessibilityAction(named: Text("Forget"), forget)
        .accessibilityIdentifier("home.idea." + (idea.app.isEmpty ? idea.icon ?? "poki" : idea.app))
    }

    /// The prototype's thin-line task glyphs, mapped from the app or carried action behind each
    /// suggestion. Unknown remembered apps use a neutral sparkle rather than a blank tile.
    private var symbolName: String {
        if idea.icon == "github" { return "star.fill" }
        let app = idea.app.lowercased()
        if app.contains("mobilecal") { return "calendar" }
        if app.contains("mobilenotes") { return "doc.text" }
        if app.contains("slideshow") { return "photo.on.rectangle.angled" }
        if app.contains("itakeaway") || app.contains("ubereats") || app.contains("doordash") { return "fork.knife" }
        if app.contains("starbucks") { return "cup.and.saucer.fill" }
        if app.contains("instagram") { return "camera.fill" }
        if app.contains("uberclient") { return "car.fill" }
        if app.contains("tencent.xin") || app.contains("messages") || app.contains("slack") { return "message.fill" }
        if app.contains("taobao") || app.contains("pinduoduo") || app.contains("jd") { return "cart.fill" }
        if app.contains("dianping") { return "fork.knife" }
        if app.contains("red") || app.contains("xiaohongshu") { return "book.fill" }
        if app.contains("map") { return "map.fill" }
        return "sparkles"
    }
}

/// The card's press: it lifts a little under the finger, unless Reduce Motion is on. The card surface
/// is drawn by the style with it, so the whole card answers the press.
private struct ShortcutCardButtonStyle: ButtonStyle {
    var reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // The card's own inset is above; the shared surface supplies fill, outline, radius and shadow.
            .pokiCard(padding: 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .opacity(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Where a view is on the screen at this moment, asked of UIKit, for the long-press menu's arrow.
private struct ScreenPlace: UIViewRepresentable {
    final class Probe {
        weak var view: UIView?
        var frame: CGRect { view.map { $0.convert($0.bounds, to: nil) } ?? .zero }
    }

    var probe: Probe

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        probe.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { probe.view = view }
}

/// A card's menu: Edit and Forget, listed as a system menu lists them, in a popover over the card.
private struct ShortcutMenu: View {
    var edit: () -> Void
    var forget: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            item("Edit", symbol: "pencil", ink: Color(.label), action: edit)
                .accessibilityIdentifier("shortcut.menu.edit")
            item("Forget", symbol: "eye.slash", ink: Color(.systemRed), action: forget)
                .accessibilityIdentifier("shortcut.menu.forget")
        }
        .padding(.vertical, 6)
        .frame(minWidth: 190)
        .presentationCompactAdaptation(.popover)
    }

    private func item(_ title: LocalizedStringKey, symbol: String, ink: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 24)
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.allo(.body)).foregroundStyle(ink)
            .padding(.horizontal, 18).frame(minHeight: 46).contentShape(.rect)
        }
        .buttonStyle(ShortcutRowStyle())
    }
}

/// Legacy pill surface switches, kept only for `Marquee.swift` and its regression tests. The
/// Batch 1 home page draws suggestion cards with `PokiTheme` instead.
enum PillLook {
    static let drawnByDefault = true
    static var drawn: Bool { (drawnByDefault || PerfSwitch.on(.drawnPills)) && !PerfSwitch.on(.pillsNoGlass) }
    static var live: Bool { !drawn && !PerfSwitch.on(.pillsNoGlass) }
}
