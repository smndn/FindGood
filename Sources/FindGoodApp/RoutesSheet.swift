import SwiftUI
import FindGoodKit

/// The ways out to the web, in the order they're used: this Mac, then each route listed (the
/// warehouse over Tailscale, the iPhone's mobile data), each checked for where it reaches the web
/// from and shown with any sites resting on it. A home line (a broadband or mobile provider) is
/// what YouTube trusts; a hosting company isn't.
struct RoutesSheet: View {
    @EnvironmentObject private var model: ReviewModel
    @Environment(\.dismiss) private var dismiss
    @State private var addingName = ""
    @State private var adding = ""
    @State private var exits: [String: Route.Exit?] = [:]
    @State private var resting: [String: Date] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Download routes").font(Palette.display(26))
            Text("FindGood and Next share this list, used in order (a default picked in Next goes first). When a site asks it to slow down (YouTube's \"confirm you're not a bot\"), that site rests on that route and its downloads and searches move to the next one. When every route is resting for a site, its clips wait for later and the hunt carries on. A route that can't be reached (the iPhone unplugged, Tailscale off) is skipped for a few minutes.")
                .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(model.routes.enumerated()), id: \.offset) { index, route in
                    Rule()
                    row(route, index: index)
                }
            }
            .background(RoundedRectangle(cornerRadius: Metrics.radius).fill(Color.white.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius).stroke(Palette.rule))
            HStack {
                TextField("Name", text: $addingName)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12)).frame(width: 120)
                TextField("socks5h://warehouse:1080 or http://user:pass@host:port", text: $adding)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    .onSubmit(add)
                Button("Add", action: add).buttonStyle(.pill(.ink, compact: true)).disabled(Route(proxy: adding) == nil)
            }
            Text("The warehouse uses Tailscale. For Simon's iPhone (USB), plug it into this Mac and turn on Personal Hotspot. No proxy app is needed. Next's Settings › Downloads can choose the phone as the default.")
                .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.pill(.ink)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 600)
        .background(Palette.paper)
        .task { await check() }
    }

    private func row(_ route: Route, index: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(index.map { "\($0 + 1)" } ?? "1").font(Palette.mono(11)).foregroundStyle(Palette.muted).frame(width: 14, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                if let index {
                    TextField("Name", text: Binding(get: { model.routes[safe: index]?.name ?? "" },
                                                    set: { name in if model.routes.indices.contains(index) { model.routes[index].name = name } }))
                        .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
                } else {
                    Text("This Mac").font(.system(size: 13, weight: .semibold))
                }
                if let proxy = route.proxy { Text(proxy).font(Palette.mono(10)).foregroundStyle(Palette.muted).lineLimit(1) }
                let rests = resting.filter { route.owns($0.key) && $0.value > Date() }.sorted { $0.key < $1.key }
                ForEach(rests, id: \.key) { key, until in
                    Text(key == route.downKey ? "Couldn't be reached; tried again at \(until.formatted(date: .omitted, time: .shortened))"
                         : "\(FindRun.siteName(HostGate.site(ofKey: key)).capitalizedFirst) resting until \(until.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
            }
            Spacer()
            switch exits[route.key("route")] {
            case .none: ProgressView().controlSize(.small)
            case .some(nil): Text("Can't be reached now").font(.system(size: 11)).foregroundStyle(Palette.muted)
            case .some(let exit?):
                VStack(alignment: .trailing, spacing: 2) {
                    Text(exit.address).font(Palette.mono(11))
                    Text([exit.network, exit.place].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
            }
            if let index {
                HStack(spacing: 4) {
                    Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0).help("Use this route sooner")
                    Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == model.routes.count - 1).help("Use this route later")
                    Button { model.routes.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .help("Remove this route")
                }
                .buttonStyle(.plain).foregroundStyle(Palette.muted).frame(minHeight: 28)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func move(_ index: Int, by step: Int) {
        let target = index + step
        guard model.routes.indices.contains(index), model.routes.indices.contains(target) else { return }
        model.routes.swapAt(index, target)
    }

    private func add() {
        // Names key the rests, so each is kept apart.
        var name = addingName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, model.routes.contains(where: { $0.name == name }) { name += " \(model.routes.count + 1)" }
        guard let route = Route(proxy: adding, name: name), let proxy = route.proxy, !model.routes.contains(where: { $0.proxy == proxy }) else { return }
        model.routes.append(route)
        adding = ""
        addingName = ""
        Task { exits[route.key("route")] = .some(await route.exit()) }
    }

    private func check() async {
        resting = await HostGate.shared.resting
        await withTaskGroup(of: (String, Route.Exit?).self) { group in
            for route in model.routes {
                group.addTask { (route.key("route"), await route.exit()) }
            }
            for await (key, exit) in group { exits[key] = .some(exit) }
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
