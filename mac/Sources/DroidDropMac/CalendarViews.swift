import AppKit
import SwiftUI

/// The settings tab for merging the calendars.
struct CalendarSettings: View {
    @ObservedObject var sync: CalendarSync
    @ObservedObject var link: LinkModel
    @State private var sheet: Sheet?

    enum Sheet: String, Identifiable { case calendars, plan, reviews; var id: String { rawValue } }

    var body: some View {
        Section {
            Toggle(isOn: $sync.isOn) {
                Text("Merge the Mac's and the phone's calendars")
                Text("Events from one also show on the other, whether they're in iCloud, Google or another account.")
            }
            if sync.isOn {
                status
                Picker(selection: $sync.every) {
                    Text("5 minutes").tag(TimeInterval(300))
                    Text("15 minutes").tag(TimeInterval(900))
                    Text("30 minutes").tag(TimeInterval(1800))
                    Text("Hour").tag(TimeInterval(3600))
                    Text("3 hours").tag(TimeInterval(10800))
                    Text("6 hours").tag(TimeInterval(21600))
                } label: {
                    Text("Also sync every")
                    Text("It already syncs when something changes, when the Mac wakes up and when the phone connects.")
                }
            }
        } footer: {
            FooterText("Nothing is ever deleted for you. If you delete an event on one side, it stays on the other. If you change one, it changes on both. Nobody gets an invitation or an update: events with other people in them are copied without those people, and the original is never changed.")
        }
        if sync.isOn, sync.choice != nil {
            Section {
                LabeledContent {
                    Button("Choose…") { sheet = .calendars }.disabled(sync.calendars.isEmpty)
                } label: {
                    Text("Calendars")
                    Text(calendarsText)
                }
                LabeledContent {
                    Button("Review…") { sheet = .reviews }.disabled(sync.plan.reviews.isEmpty)
                } label: {
                    Text("Duplicates and doubts")
                    Text(sync.plan.reviews.isEmpty ? "Nothing to review" : "\(sync.plan.reviews.count) for you to decide")
                }
                ForEach(notes, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
            }
            .sheet(item: $sheet) { which in
                switch which {
                case .calendars: CalendarChooser(sync: sync, choice: sync.choice ?? CalChoice())
                case .plan: CalendarPreview(sync: sync)
                case .reviews: CalendarReviews(sync: sync)
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch sync.state {
        case .off: EmptyView()
        case .needsMac(.hostTooOld): problem("Update \(AppDefaults.embedded ? "MacMod's" : "DroidDrop") first, so macOS can ask about your calendars")
        case .needsMac(.denied):
            problem("macOS doesn't allow access to your calendars") {
                Button("Open System Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
                }
            }
        case .needsMac: problem("macOS asks whether that's allowed. Choose full access.")
        case .noPhone: row("The phone isn't connected right now", "It goes on once it is.")
        case .needsPhone:
            problem("The phone has to allow it too") {
                Button("Ask the Phone") { sync.askPhone(link.phones.filter { link.online.contains($0.id) }) }
            }
            FooterText("Or on the phone, open DroidDrop and turn on Calendars on your Mac. If that isn't there, update DroidDrop on the phone.")
        case .looking: busy("Comparing the calendars…")
        case .merging: busy("Merging…")
        case .ready:
            LabeledContent {
                Button("Look and Merge…") { sheet = .plan }.buttonStyle(.borderedProminent)
            } label: {
                Text("Ready to merge")
                Text(CalendarPreview.summary(sync.plan))
            }
        case .upToDate(let when):
            LabeledContent {
                Button("Check Now") { sync.check() }
            } label: {
                Label { Text("Up to date") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                Text("Checked at \(when.formatted(date: .omitted, time: .shortened))")
            }
        case .failed(let why): problem(why) { Button("Try Again") { sync.check() } }
        }
    }

    private func row(_ title: String, _ detail: String) -> some View {
        LabeledContent { EmptyView() } label: { Text(title); Text(detail) }
    }
    private func busy(_ text: String) -> some View { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) } }
    private func problem(_ text: String) -> some View { problem(text) { EmptyView() } }
    private func problem<B: View>(_ text: String, @ViewBuilder button: () -> B) -> some View {
        HStack {
            Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Spacer()
            button()
        }
    }

    private var calendarsText: String {
        func count(_ n: Int) -> String { n == 1 ? "1 calendar" : "\(n) calendars" }
        return "\(count(sync.choice?.mac.count ?? 0)) on the Mac, \(count(sync.choice?.phone.count ?? 0)) on the phone"
    }

    private var notes: [String] {
        let p = sync.plan
        var all: [String] = []
        if p.kept > 0 { all.append(p.kept == 1 ? "1 event was deleted on one side and is still on the other." : "\(p.kept) events were deleted on one side and are still on the other.") }
        if !p.impossible.isEmpty { all.append("Can't be copied, because of how they repeat: " + p.impossible.prefix(3).map(\.title).joined(separator: ", ") + (p.impossible.count > 3 ? "…" : ".")) }
        if p.restless > 0 { all.append("Another app keeps changing \(p.restless) of the events back, so DroidDrop leaves those alone for a day.") }
        return all
    }
}

private struct CalendarDot: View {
    let color: String
    var body: some View {
        let n = Int(color.dropFirst(), radix: 16) ?? 0x8E8E93
        Circle().fill(Color(red: Double(n >> 16 & 255) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255)).frame(width: 9, height: 9)
    }
}

/// Which calendars take part, and where copies go.
struct CalendarChooser: View {
    @ObservedObject var sync: CalendarSync
    @State var choice: CalChoice
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Which calendars take part?").font(.headline)
            Form {
                side(.mac, "On this Mac", "Events from the phone go to", $choice.mac, $choice.macTarget, "A new calendar, From Phone")
                side(.phone, "On \(sync.phone?.name ?? "the phone")", "Events from the Mac go to", $choice.phone, $choice.phoneTarget, "A new one only on the phone, From Mac")
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            HStack {
                Text("You'll see what happens before anything does.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") { sync.choose(choice); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500, height: 560)
    }

    private func side(_ side: CalSide, _ title: String, _ question: String, _ on: Binding<Set<String>>, _ target: Binding<String?>, _ new: String) -> some View {
        Section {
            ForEach(sync.calendars[side] ?? []) { c in
                Toggle(isOn: Binding(get: { on.wrappedValue.contains(c.id) }, set: { if $0 { on.wrappedValue.insert(c.id) } else { on.wrappedValue.remove(c.id) } })) {
                    HStack(spacing: 7) { CalendarDot(color: c.color); Text(c.name) }
                    let more = detail(c, side)
                    if !more.isEmpty { Text(more) }
                }
            }
            Picker(question, selection: target) {
                Text(new).tag(String?.none)
                ForEach((sync.calendars[side] ?? []).filter(\.writable)) { Text($0.name).tag(Optional($0.id)) }
            }
            if side == .phone, let t = choice.phoneTarget, sync.mirrors.values.contains(t) {
                Label("Your Mac shows this calendar too, so you'd see every copy twice there. Choose a new one instead.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
        } header: { Text(title) }
    }

    private func detail(_ c: CalInfo, _ side: CalSide) -> String {
        var parts = c.account == c.name ? [] : [c.account] // Google names someone's main calendar after the account
        if side == .mac, sync.mirrors[c.id] != nil { parts.append("also on the phone, so there's nothing to copy") }
        else if side == .phone, sync.mirrors.values.contains(c.id) { parts.append("also on this Mac, so there's nothing to copy") }
        else if !c.writable { parts.append("read only") }
        let text = parts.joined(separator: " · ")
        return c.account == c.name ? text.prefix(1).uppercased() + text.dropFirst() : text
    }
}

/// What the merge will do, before it does anything.
struct CalendarPreview: View {
    @ObservedObject var sync: CalendarSync
    @Environment(\.dismiss) private var dismiss

    static func summary(_ p: CalPlan) -> String {
        var parts = ["\(p.copies[.mac]!.count) to add to your Mac", "\(p.copies[.phone]!.count) to add to your phone"]
        if !p.changes.isEmpty { parts.append("\(p.changes.count) to change") }
        if p.shared > 0 { parts.append("\(p.shared) already on both") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("This is what happens").font(.headline)
                Text(Self.summary(sync.plan) + ".\nNothing is deleted.").font(.callout).foregroundStyle(.secondary)
            }
            List {
                part("Added to your Mac", sync.plan.copies[.mac]!)
                part("Added to your phone", sync.plan.copies[.phone]!)
                part("Changed", sync.plan.changes.map(\.event))
                if !sync.plan.reviews.isEmpty {
                    Section("Left alone until you review them") { Text("\(sync.plan.reviews.count) duplicates or doubts") }
                }
            }
            .listStyle(.bordered)
            FooterText("From a year ago until two years ahead. Later changes follow by themselves while the phone is connected.")
            HStack {
                Spacer()
                Button("Not Now") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Merge") { sync.merge(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 560)
    }

    @ViewBuilder private func part(_ title: String, _ events: [CalEvent]) -> some View {
        if !events.isEmpty {
            Section("\(title) (\(events.count))") {
                // Numbers alone would be the same in each section, and then the list shows one section's events in another.
                ForEach(Array(events.sorted { $0.start < $1.start }.enumerated()).map { (id: "\(title) \($0.offset)", event: $0.element) }, id: \.id) {
                    EventLine(event: $0.event, sync: sync)
                }
            }
        }
    }
}

private struct EventLine: View {
    let event: CalEvent
    @ObservedObject var sync: CalendarSync

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(event.title.isEmpty ? "No title" : event.title).lineLimit(1)
            Text([when, event.place, calendar].filter { !$0.isEmpty }.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var calendar: String { sync.calendars.values.joined().first { $0.id == event.cal }?.name ?? "" }

    private var when: String {
        let repeats = event.repeats ? ", repeats" : ""
        if event.allDay { return CalTime.midnight(event.start).formatted(date: .abbreviated, time: .omitted) + repeats }
        return Date(timeIntervalSince1970: Double(event.start) / 1000).formatted(date: .abbreviated, time: .shortened) + repeats
    }
}

/// Duplicates, and events that may be the same.
struct CalendarReviews: View {
    @ObservedObject var sync: CalendarSync
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Deleting?

    struct Deleting: Identifiable { let event: CalEvent; let review: CalReview; var id: String { event.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Duplicates and doubts").font(.headline)
                Text("Nothing here changes until you choose.").font(.callout).foregroundStyle(.secondary)
            }
            if sync.plan.reviews.isEmpty {
                Text("Nothing left to review").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(sync.plan.reviews) { review in
                    VStack(alignment: .leading, spacing: 8) { item(review) }.padding(.vertical, 6)
                }
                .listStyle(.bordered)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 500, height: 560)
        .alert("Delete this event?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { d in
            Button("Delete", role: .destructive) { sync.delete(d.event, of: d.review) }
            Button("Cancel", role: .cancel) {}
        } message: { d in
            Text("“\(d.event.title)” is deleted from its calendar\(d.event.repeats ? ", with all the times it repeats" : ""). The other one stays.")
        }
    }

    @ViewBuilder private func item(_ review: CalReview) -> some View {
        switch review.kind {
        case .duplicate(let side):
            Text(side == .mac ? "Twice on your Mac" : "Twice on your phone").font(.callout.weight(.medium))
            ForEach(review.events) { e in
                HStack {
                    EventLine(event: e, sync: sync)
                    Spacer()
                    let fixed = e.people || sync.calendars[side]?.first { $0.id == e.cal }?.writable != true
                    Button(role: .destructive) { deleting = Deleting(event: e, review: review) } label: {
                        Text("Delete…").foregroundStyle(fixed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    }
                        .disabled(fixed)
                        .help(e.people ? "Other people are in this event, and deleting it could send them a message" : "")
                }
            }
            Button("Keep Both") { sync.settle(review) }
        case .maybeSame:
            Text("Is this the same event?").font(.callout.weight(.medium))
            labeled("Mac", review.events[0])
            labeled("Phone", review.events[1])
            HStack {
                Button("Same Event") { sync.join(review) }
                Button("Different, Show Both") { sync.settle(review) }
            }
        case .clash(_, let fields):
            Text("Changed on both sides: \(fields.map(name).joined(separator: ", "))").font(.callout.weight(.medium))
            labeled("Mac", review.events[0])
            labeled("Phone", review.events[1])
            HStack {
                Button("Use the Mac's") { sync.pick(.mac, for: review) }.disabled(review.events[1].people)
                Button("Use the Phone's") { sync.pick(.phone, for: review) }.disabled(review.events[0].people)
            }
        }
    }

    private func labeled(_ side: String, _ e: CalEvent) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(side).font(.callout).foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
            EventLine(event: e, sync: sync)
        }
    }

    private func name(_ f: CalField) -> String {
        switch f { case .title: return "title"; case .place: return "place"; case .notes: return "notes"; case .when: return "time" }
    }
}
