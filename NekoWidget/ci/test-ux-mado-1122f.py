#!/usr/bin/env python3
"""11/22f: まど usability — the list's cards show each まど's newest photo
(A4), and right after 「作る」 the one thing to do is inviting (A5). Source pins."""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def section(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin + len(start))]


WINDOW = read("NekoWidget/Views/GroupWindowView.swift")
SETUP = read("NekoWidget/Views/GroupWindowSetupView.swift")


class ListCardCoverTests(unittest.TestCase):
    def test_sync_can_receive_the_newest_photo_alone(self):
        self.assertIn("func sync(background: Bool) async { await sync(background: background, newestOnly: false) }", WINDOW)
        sync = section(WINDOW, "    func sync(background: Bool, newestOnly: Bool) async {", "    func updateHomeScreenPhoto()")
        self.assertIn("? (photos.max(by: { $0.createdAt < $1.createdAt }).map { [$0] } ?? [])", sync)
        self.assertIn("for photo in receiving {", sync)
        # The same receive path: moderation check, keep, Widget copy.
        loop = section(sync, "for photo in receiving {", "morePhotosComing = stopped")
        self.assertIn("await receive(photo, me: latest.myParticipantID)", loop)
        self.assertIn("await updateHomeScreenPhoto()", sync)

    def test_the_list_reads_each_window_in_the_background(self):
        model = section(WINDOW, "final class GroupWindowListModel: ObservableObject {", "struct GroupWindowCreateScreen: View {")
        load = section(model, "    func load() async {", "private func renewPendingKeys()")
        self.assertIn("renewPendingKeys()\n            refreshCovers()", load)
        covers = section(model, "    private func refreshCovers() {", "/// Set when the relay answers")
        self.assertIn("guard coverRefresh == nil else { return }", covers)
        self.assertIn("$0.state == .active && !GroupWindowPresentation.isPaused($0)", covers)
        self.assertIn("SharingForegroundGap.allows(since: Self.coverRefreshedAt[$0.id])", covers)
        self.assertIn("GroupWindowListNavigation.shared.openedWindow?.windowID != window.id", covers)
        self.assertIn("await SharingPersonAction.automatic { await model.sync(background: true, newestOnly: true) }", covers)
        self.assertIn("private static var coverRefreshedAt", model)

    def test_card_redraws_and_keeps_the_safety_filters(self):
        card = section(WINDOW, "private struct GroupWindowCard: View {", "private struct WindowCardEmptyCover: View {")
        self.assertIn("coverRevision += 1", card)
        self.assertIn("await loadCover(); await loadNewMark()", card)
        cover = section(card, "private func windowCardCover(", "\n}\n")
        self.assertIn("!$0.isHidden && !safety.hasReported($0.id, in: windowID) && !withdrawn.contains($0.id)", cover)
        self.assertIn("GroupWidgetCache.withdrawnPhotoIDs(windowID: windowID)", cover)
        self.assertIn("return .empty", cover)
        self.assertIn("return .unknown", cover)
        # Blocked and hidden people are left out by the store itself.
        self.assertIn("await store.coverEntries(windowID: windowID)", cover)
        # The Widget copy the card reads first skips the same photos.
        home = section(WINDOW, "@MainActor static func refreshKept(", "/// Reconcile every existing placement")
        self.assertIn("!$0.isHidden && !safety.hasReported($0.id, in: windowID) && !withdrawn.contains($0.id)", home)


class FirstInviteTests(unittest.TestCase):
    def test_create_opens_the_invitation_then_the_window(self):
        create = section(WINDOW, "struct GroupWindowCreateScreen: View {", "struct GroupWindowStandardsAgreement: View {")
        body = section(create, "    var body: some View {", "    private var form: some View {")
        self.assertLess(body.index("GroupWindowScreen(client: model.client, windowID: createdWindowID,"),
                        body.index("GroupWindowFirstInviteScreen(client: model.client, windowID: createdWindowID,"))
        self.assertIn("invitedOrLater = true", body)
        self.assertNotIn("GroupWindowMembersScreen(", body)

    def test_the_first_screen_has_one_primary_and_a_quiet_later(self):
        first = section(WINDOW, "struct GroupWindowFirstInviteScreen: View {", "// MARK: - People blocked")
        self.assertEqual(first.count(".buttonStyle(.borderedProminent)"), 1)
        # 11/23 (猫友のまど): the one primary is 「招待する」 (family or friends, 11/23).
        self.assertIn('Text("招待する")', first)
        self.assertNotIn('猫友を招く', first)
        self.assertNotIn('Label("招待リンクを送る"', first)
        self.assertIn('Button("あとで") { onDone() }', first)
        self.assertLess(first.index('"group-window-first-invite-send"'), first.index('"group-window-first-invite-later"'))
        self.assertIn("WindowCardEmptyCover()", first)
        # The existing invitation steps and sheet, no new server call.
        self.assertIn("GroupWindowMembersModel(client: client, windowID: windowID)", first)
        # 11/23: the same steps, now shared with the other 「招待する」 places.
        self.assertIn("await model.invitationToShare()", first)
        steps = section(SETUP, "    func invitationToShare() async -> GroupInvitation? {", "    func revokeInvitation() async {")
        self.assertLess(steps.index("await revokeInvitation()"), steps.index("await createInvitation()"))
        self.assertIn("guard canInvite else { return nil }", steps)
        self.assertIn("GroupInvitationShareSheet(", first)
        self.assertIn(".background(FirstInviteNavigationExit(onPop: onLeave))", first)
        self.assertNotIn("placeOnHomeScreenAction", first)

    def test_completed_invitation_leaves_only_after_sheet_dismissal(self):
        first = section(WINDOW, "struct GroupWindowFirstInviteScreen: View {", "// MARK: - People blocked")
        # FamilyJourneyTests exercises both callback orders and late results.
        sheet = section(first, ".sheet(item: $share.presentation, onDismiss:", ".presentationDetents")
        self.assertIn("if share.didDismiss() { onDone() }", sheet)
        self.assertIn("let attempt = presentation.id", sheet)
        self.assertIn("onFinish: { share.finish(attempt) }", sheet)
        self.assertIn("onCompleted: { if share.didComplete(attempt) { onDone() } }", sheet)
        self.assertNotIn("onCompleted: onDone", sheet)

    def test_share_sheet_reports_a_completed_share(self):
        sheet = section(WINDOW, "struct GroupInvitationShareSheet: UIViewControllerRepresentable {", "struct WorkingLabel: View {")
        self.assertIn("var onCompleted: (() -> Void)? = nil", sheet)
        self.assertIn("if completed { onCompleted?() }", sheet)
        self.assertLess(sheet.index("let onFinish: () -> Void"), sheet.index("var onCompleted"))

    def test_place_on_home_screen_stays_on_members(self):
        members = section(WINDOW, "    private var membersScreen: some View {", "/// The red error line")
        self.assertIn("offersWidgetPlacement: true", members)
        self.assertEqual(SETUP.count('"group-window-place-widget"'), 1)

    def test_notification_permission_follows_the_first_invite(self):
        self.assertNotIn("招待リンクは、まどの「メンバー」から作れます。", WINDOW)
        create = section(WINDOW, "    func create(name: String, ownerName: String) async -> GroupWindow? {", "struct GroupWindowCreateScreen: View {")
        self.assertIn("_ = try? await client.createInvitation(windowID: window.id", create)
        model = create.split("extension EnvironmentValues", 1)[0]
        self.assertNotIn("requestPermission: true", model)
        form = section(WINDOW, "struct GroupWindowCreateScreen: View {", "private var form: some View {")
        detail = section(form, "if invitedOrLater {", "} else {")
        self.assertIn("GroupWindowScreen(client:", detail)
        self.assertIn(".onAppear(perform: requestNotificationsOnce)", detail)
        self.assertIn("onLeave: requestNotificationsOnce", form)
        self.assertLess(form.index("requestedPermission = true"), form.index("requestNotifications()"))


if __name__ == "__main__":
    unittest.main()
