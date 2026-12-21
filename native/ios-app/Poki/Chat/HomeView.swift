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
        PokiPortrait(mood: mood, side: HomeMotion.homeAvatar, pokes: pokes)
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

    /// The home page keeps the large picture's place; the conversation bar is slimmer.
    private var pictureSide: CGFloat { home ? sizes.avatar : sizes.chatAvatar }
    private var headSpacing: CGFloat { home ? 6 : HomeMotion.chatHeadSpacing }
    private var pillHeight: CGFloat { home ? 24 : HomeMotion.chatPillHeight }

    var body: some View {
        VStack(spacing: headSpacing) {
            Color.clear.frame(width: pictureSide, height: pictureSide).picturePlace(.top)
            // Glass in a group is drawn by the group, so the capsule comes and goes rather than fading;
            // its place stays, and the bar keeps its height on both pages.
            ZStack {
                if !home {
                    // The menu is the name pill alone: the system draws its own glass around a menu's
                    // label in a glass group, and a label that held the picture's place too put the
                    // whole of Poki in one pill. The glass is on the menu, so it opens from the pill.
                    // Anchored as the picture's menu is, so its opening is seen (a SwiftUI menu's tap is
                    // not, on iOS 27) and opening it here also retires the hint on the home page.
                    PokiMenu(openModel: openModel, tapped: openDetails, openCustomization: openCustomization,
                             anchor: .below(spacing: 6),
                             accessibilityLabel: "PokiMuse, " + PokiStatusCopy.word(status),
                             accessibilityIdentifier: "chat.header.details") {
                        // The chevron says the name opens a menu, like a title menu in the system's apps.
                        // A 320 pt Split View leaves 96 pt for this capsule, so drop the chevron before
                        // letting the name crowd Settings or More.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 3) {
                                Text(verbatim: "PokiMuse")
                                    .font(.allo(.caption, .semibold)).foregroundStyle(Color(.label))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold)).imageScale(.small)
                                    .foregroundStyle(.secondary)
                            }
                            Text(verbatim: "PokiMuse")
                                .font(.allo(.caption, .semibold)).foregroundStyle(Color(.label))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .padding(.horizontal, 8).frame(minHeight: pillHeight)
                        .contentShape(Capsule())
                    }
                    .glassSurface(in: Capsule())
                    .glassAppearing()
                    .accessibilityShowsLargeContentViewer { Text(verbatim: "PokiMuse") }
                }
            }
            .frame(minHeight: pillHeight)
            .animation(HomeMotion.landing(home, reduceMotion), value: home)
        }
    }
}

// MARK: Top bar

// The middle of the bar, Poki's picture over its state, is IMessageChannelHeaderModifier from
// GetStream/stream-tutorial-projects (commit 04c8dbb, AI/AgentSkills/iMessageCloneWithSkills/
// IMessageScreens.swift; the repository has no licence file). Changed: a bar of its own instead of a
// toolbar item; the picture at the board's 56 points, with no white ring; a dot and Poki's state under it
// (board 定稿 07).

/// Shared geometry for the three round controls and the centred Poki head. Inside the 16 pt page
/// inset, the centre reserves one right-control-group width on each side: at a 320 pt screen the
/// content is 288 pt and the head keeps 96 pt between the two sides, clear of the buttons. All
/// three controls use the same 44 pt touch target and stay stable at large text sizes.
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

/// The chat's top as Messages draws a conversation's (ESP-468): the two round glass buttons float at
/// the sides, the conversations on the left and a new conversation on the right, and between them
/// in the conversation Poki's picture and name (on the home page the picture is over the greeting,
/// and the middle is empty). A tap on Poki opens its card. There is no bar behind them: the conversation passes under them through the system's scroll
/// edge effect. The new-conversation button looks the same on the home page: there, the page already
/// being a new conversation, a tap starts the message instead (`newConversation` decides what).
struct ChatTopBar: View {
    var sizes = HomeSizes()
    var status: PokiStatus
    var home: Bool
    /// A task is under way: no new conversation until it ends or is stopped.
    var busy: Bool
    /// Opens the conversations (the drawer on iPhone); nil where the list is always beside the chat.
    var openThreads: (() -> Void)?
    var newConversation: () -> Void
    /// A tap on Poki's name opens the status card.
    var openDetails: () -> Void
    /// Settings › Models, for the menu's Add Model.
    var openModel: () -> Void = {}
    var openCustomization: (() -> Void)? = nil
    /// Current context usage (percentage and source) for the Quick Actions menu's item; nil hides it.
    var contextSummary: String? = nil
    /// Opens the context usage sheet from the Quick Actions menu.
    var openContext: (() -> Void)? = nil
    /// Reports the bar's laid-out height so the conversation can keep its first line clear of it.
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modeController) private var modes
    @Environment(\.openPokiSettings) private var openSettings
    /// Taps on New Conversation on the home page, for a light tap in the hand.
    @State private var homeTaps = 0
    /// 详细视图 / 精简视图, persisted across launches and shared with the usage strip and sandbox status.
    @AppStorage(ChatViewDensity.storageKey) private var densityRaw = ChatViewDensity.defaultValue.rawValue

    var body: some View {
        ZStack(alignment: .top) {
            HStack {
                if let openThreads {
                    Button(action: openThreads) { glyph("line.3.horizontal", side: ChatTopBarLayout.controlSide) }
                        .buttonStyle(.plain)
                        .glassSurface(in: Circle(), interactive: true)
                        .accessibilityLabel(Text("Conversations"))
                        .accessibilityIdentifier("chat.threads")
                        .accessibilityShowsLargeContentViewer {
                            Label("Conversations", systemImage: "line.3.horizontal")
                        }
                }
                Spacer(minLength: 8)
                HStack(spacing: ChatTopBarLayout.controlGap) {
                    Button {
                        openSettings?()
                    } label: {
                        glyph("gearshape", side: ChatTopBarLayout.controlSide)
                    }
                    .buttonStyle(.plain)
                    .glassSurface(in: Circle(), interactive: true)
                    .accessibilityLabel(Text("Settings"))
                    .accessibilityIdentifier("home.settings")
                    .accessibilityShowsLargeContentViewer {
                        Label("Settings", systemImage: "gearshape")
                    }

                Menu {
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
                        ForEach(PokiMode.allCases) { mode in
                            Button {
                                modes.select(mode)
                            } label: {
                                Label {
                                    Text(verbatim: mode.title)
                                } icon: {
                                    Image(systemName: modes.preference == mode ? "checkmark" : mode.symbol)
                                }
                            }
                            .accessibilityIdentifier("home.mode.\(mode.rawValue)")
                        }
                    } label: {
                        Label {
                            Text(verbatim: ModeCopy.text(en: "Mode", zhHans: "模式", zhHant: "模式"))
                        } icon: {
                            Image(systemName: modes.preference.symbol)
                        }
                    }
                    .accessibilityIdentifier("home.modeMenu")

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

                    if let openThreads {
                        Button {
                            openThreads()
                        } label: {
                            Label("Conversations", systemImage: "line.3.horizontal")
                        }
                        .accessibilityIdentifier("home.conversations")
                    }
                } label: {
                    glyph("ellipsis", side: ChatTopBarLayout.controlSide)
                }
                .buttonStyle(.plain)
                .glassSurface(in: Circle(), interactive: true)
                .sensoryFeedback(.impact(weight: .light), trigger: homeTaps)
                .accessibilityLabel(Text(verbatim: ModeCopy.text(en: "More", zhHans: "更多", zhHant: "更多")))
                .accessibilityIdentifier("home.quickActions")
                .accessibilityShowsLargeContentViewer {
                    Label {
                        Text(verbatim: ModeCopy.text(en: "More", zhHans: "更多", zhHant: "更多"))
                    } icon: {
                        Image(systemName: "ellipsis")
                    }
                }
                }
            }
            .padding(.top, topBarPictureSide > ChatTopBarLayout.controlSide ? (topBarPictureSide - ChatTopBarLayout.controlSide) / 2 : 0)
            PokiHead(status: status, home: home, openModel: openModel, openDetails: openDetails,
                     openCustomization: openCustomization)
                .allowsHitTesting(!home)
                .accessibilityHidden(home)
                .padding(.horizontal, ChatTopBarLayout.centerInset(home: home))
        }
        .glassGroup()
        .padding(.horizontal, ChatTopBarLayout.edgeInset).padding(.top, 2).padding(.bottom, 4)
        .frame(maxWidth: 720)
        // A bar's controls stop growing where the system's bars do.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            onHeightChange(height)
        }
    }

    /// The picture's side in this bar: large on the home page, compact in the conversation.
    private var topBarPictureSide: CGFloat { home ? sizes.avatar : sizes.chatAvatar }

    private func glyph(_ symbol: String, dim: Bool = false, side: CGFloat? = nil) -> some View {
        Image(systemName: symbol)
            .font(.allo(.body, .semibold))
            .foregroundStyle(Color(.label).opacity(dim ? 0.35 : 1))
            .frame(width: side ?? sizes.button, height: side ?? sizes.button)
            .contentShape(.circle)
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
        [idea("Slack", AppLocalization.text(LocalizedStringResource("Tell the team I’m late"))),
         idea("Messages", AppLocalization.text(LocalizedStringResource("Text Mom I’m on my way"))),
         idea("Uber", AppLocalization.text(LocalizedStringResource("Book a ride home"))),
         idea("Starbucks", AppLocalization.text(LocalizedStringResource("Order my usual coffee"))),
         idea("Notes", AppLocalization.text(LocalizedStringResource("Add milk to my list"))),
         idea("Instagram", AppLocalization.text(LocalizedStringResource("Post today’s photo")))].compactMap { $0 }
    }

    /// The apps people in mainland China use every day, written in Chinese rather than translated from
    /// the English set. A tap only fills the field and the caret lands at the end, so a request that
    /// needs a contact, a topic, a product or a place ends where that goes, for the owner to finish.
    private static var simplifiedChinese: [HomeShortcut] {
        [idea(app: "com.tencent.xin", AppLocalization.text(LocalizedStringResource("Send a message")),
              prompt: AppLocalization.text(LocalizedStringResource("Send a WeChat message to "))),
         idea(app: "com.taobao.taobao4iphone", AppLocalization.text(LocalizedStringResource("Check delivery")),
              prompt: AppLocalization.text(LocalizedStringResource("Open Taobao and check the delivery status of my latest order"))),
         idea(app: "com.dianping.dpscope", AppLocalization.text(LocalizedStringResource("Find nearby restaurants")),
              prompt: AppLocalization.text(LocalizedStringResource("Find top-rated nearby restaurants on Dianping"))),
         idea(app: "com.meituan.itakeaway", AppLocalization.text(LocalizedStringResource("Order takeout")),
              prompt: AppLocalization.text(LocalizedStringResource("Open Meituan Waimai and find good food nearby"))),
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
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 28

    var body: some View {
        let dark = scheme == .dark
        VStack(spacing: 0) {
            Text(verbatim: HomeGreeting.hello(at: date))
                .foregroundStyle(dark ? Color(hex: 0xF4F4F1) : Color(hex: 0x111110))
            Text(verbatim: HomeGreeting.ask)
                .foregroundStyle(dark ? Color(hex: 0x8D8D87) : Color(hex: 0x6F6F69))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Prominent.font(size: 28, relativeTo: .title, .bold))
        .tracking(-0.3 * size / 28)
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
    /// Below this offered height the suggestions join the document flow in a ScrollView instead of
    /// overlaying the bottom of the page. iPhone SE 2/3 (375 × 667) and shorter devices take this
    /// path; 390 × 844 and taller keep the fixed 2 × 2 presentation.
    static let minimumNonScrollingHeight: CGFloat = 720
    static let gapAboveSuggestions: CGFloat = 24
    static let suggestionsBottomInset: CGFloat = 34
    static let suggestionLimit = 4
    static let suggestionSpacing: CGFloat = 10
    static let suggestionHorizontalPadding: CGFloat = 16
    static let suggestionMaxWidth: CGFloat = 560

    static func scrolls(height: CGFloat, inset: CGFloat, headerHeight: CGFloat, gridHeight: CGFloat,
                         typeSize: DynamicTypeSize, verticalSizeClass: UserInterfaceSizeClass?) -> Bool {
        if typeSize.isAccessibilitySize || verticalSizeClass == .compact || height < minimumNonScrollingHeight { return true }
        guard headerHeight > 0, gridHeight > 0 else { return false }
        // Both layouts place the measured header at `inset` from the top (fixed uses 24 + an
        // (inset-24) offset; flowing uses top padding inset). The suggestions rise from the bottom.
        let fixedTop = inset
        let needed = fixedTop + headerHeight + gapAboveSuggestions + gridHeight + suggestionsBottomInset
        return needed > height
    }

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
    /// Measured header and grid heights drive the fit decision for Auto copy and SetupHint footers.
    @State private var headerHeight: CGFloat = 0
    @State private var gridHeight: CGFloat = 0
    /// Latched while the keyboard/editor is up so shrinking available height never swaps branches mid-typing.
    @State private var usesFlowingLayout = false

    var body: some View {
        GeometryReader { geometry in
            let inset = max(24, min(112, geometry.size.height * 0.29 - 72))
            let liveFlowing = HomePageLayout.scrolls(height: geometry.size.height, inset: inset,
                                                       headerHeight: headerHeight, gridHeight: gridHeight,
                                                       typeSize: typeSize, verticalSizeClass: verticalSizeClass)
            let typing = writing || editorTyping
            let scrolls = typing ? usesFlowingLayout : liveFlowing
            Group {
                if scrolls {
                    ScrollView {
                        content(inset: inset, height: geometry.size.height, scrolls: true)
                    }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollDismissesKeyboard(.interactively)
                } else {
                    content(inset: inset, height: geometry.size.height, scrolls: false)
                }
            }
            .onChange(of: liveFlowing, initial: true) { _, flowing in
                if !writing && !editorTyping { usesFlowingLayout = flowing }
            }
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

    private func content(inset: CGFloat, height: CGFloat, scrolls: Bool) -> some View {
        let showPills = !writing && !editorTyping
        return VStack(spacing: 0) {
            VStack(spacing: 12) {
                // Poki's picture, 16 points over the greeting (board 头像位置 丙); the chat draws it here.
                Color.clear.frame(width: sizes.homeAvatar, height: sizes.homeAvatar)
                    .picturePlace(.home)
                    .padding(.bottom, 4)
                HomeGreetingView(date: greetedAt)
                // Mode choice (pokimuse): Poki automation, Muse sandbox, or Auto, persisted; the
                // Auto line shows the model's pick and sanitized reason, or the heuristic fallback.
                HomeModePicker()
                footer()
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            // The board's picture 258 points from the screen's top, the greeting 354: under the top
            // bar, whose middle keeps the chat's picture and name in height, that is 112 points.
            // A fixed top layout keeps the regular greeting out of the keyboard's layout pass.
            // In a scrollable layout, reserve the actual space so large text stays reachable.
            .padding(.top, scrolls && !writing ? inset : 24)
            .offset(y: scrolls || writing ? 0 : inset - 24)
            .animation(reduceMotion ? nil : HomeMotion.lift, value: writing)
            .opacity(home ? 1 : 0)
            .offset(y: home || reduceMotion ? 0 : -rise)
            .animation(HomeMotion.flight(reduceMotion), value: home)
            .onChange(of: home) { _, shown in if shown { greetedAt = .now } }

            Spacer(minLength: 24)
            if scrolls, showPills {
                suggestions()
                    // They go and come back with the keyboard, on their own curve: a fade, a slight scale
                    // and a small drop toward the field (the owner, Nov 21 2026: they jumped).
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)).combined(with: .offset(y: 10)))
            }
            Spacer().frame(height: 34)
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .overlay(alignment: .bottom) {
            if !scrolls {
                // Keep the grid mounted across keyboard open/dismiss on the regular portrait layout,
                // so dismissing the keyboard never rebuilds the cards on frame 0.
                suggestions()
                    .padding(.bottom, 34)
                    .opacity(showPills ? 1 : 0)
                    .scaleEffect(showPills || reduceMotion ? 1 : 0.96, anchor: .bottom)
                    .offset(y: showPills || reduceMotion ? 0 : 10)
                    .allowsHitTesting(showPills)
                    .accessibilityHidden(!showPills)
                    .animation(reduceMotion ? .easeInOut(duration: 0.2) : HomeMotion.lift, value: showPills)
            }
        }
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
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { gridHeight = $0 }
        .logStartupAppearance(.suggestions)
        .opacity(home ? 1 : 0)
        .offset(y: home || reduceMotion ? 0 : 14)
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

/// One suggestion card in the home page's 2 × 2 grid: the app's icon, its name as the label and the
/// action as the title. An edited one with no app this iPhone knows is Poki's icon and the words.
/// A tap fills the message field and a long press opens its Edit / Forget menu. The card's frame on
/// screen is kept for that popover's arrow. The surface is PokiTheme's card, with the ink colours
/// following light and dark mode and the text growing with Dynamic Type.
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
    @ScaledMetric(relativeTo: .subheadline) private var iconSide = 32.0

    var body: some View {
        Button { if !locked { pick() } } label: {
            HStack(alignment: .top, spacing: 10) {
                AppIconView(app: idea.app, size: min(36, iconSide), alwaysLight: true, carried: idea.icon)
                VStack(alignment: .leading, spacing: 3) {
                    if !idea.appName.isEmpty {
                        Text(verbatim: idea.appName)
                            .font(.allo(.caption, .semibold))
                            .foregroundStyle(PokiTheme.ink2)
                            .lineLimit(1)
                    }
                    Text(verbatim: idea.text)
                        .font(.allo(.subheadline, .semibold))
                        .foregroundStyle(PokiTheme.ink)
                        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .contentShape(.rect)
        }
        .buttonStyle(ShortcutCardButtonStyle(reduceMotion: reduceMotion))
        .background(ScreenPlace(probe: place))
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in hold(place.frame) })
        .accessibilityLabel(Text(verbatim: [idea.appName, idea.text].filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityHint(Text("Puts this in the message field"))
        // What the menu offers, for VoiceOver, which has no long press.
        .accessibilityAction(named: Text("Edit"), edit)
        .accessibilityAction(named: Text("Forget"), forget)
        .accessibilityIdentifier("home.idea." + (idea.app.isEmpty ? idea.icon ?? "poki" : idea.app))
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
