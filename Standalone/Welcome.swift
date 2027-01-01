import AppKit
import SwiftUI

enum RedboxAction {
  case pick, front, display, file, clipboard, sample, gaze, recalibrate, shortcut, paste, help,
    privacy, quit
}

@MainActor final class WelcomeState: ObservableObject {
  @Published var tracking = false
  @Published var pending = false
  @Published var shortcut = false
  @Published var paste = false
  @Published var message = ""
  @Published var report = ""
  @Published var accessibility = false
  @Published var screen = false
  var send: (RedboxAction) -> Void = { _ in }
}

private let red = Color(red: 0.89, green: 0.16, blue: 0.18)
private let ink = Color(red: 0.105, green: 0.12, blue: 0.16)
private let subtle = Color(red: 0.35, green: 0.38, blue: 0.44)

private struct MiniEditor: View {
  var body: some View {
    ZStack(alignment: .topLeading) {
      RoundedRectangle(cornerRadius: 11).fill(.white)
        .shadow(color: Color(red: 0.39, green: 0.23, blue: 0.21).opacity(0.15), radius: 12, y: 6)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 4) {
          ForEach([Color(red: 1, green: 0.44, blue: 0.39), .orange, .green], id: \.self) { c in
            Circle().fill(c.opacity(0.84)).frame(width: 6, height: 6)
          }
        }.frame(height: 25)
        Divider().padding(.horizontal, -12)
        HStack(spacing: 13) {
          VStack(alignment: .leading, spacing: 7) {
            ForEach([25, 35, 28, 31], id: \.self) { w in
              Capsule().fill(Color(red: 0.86, green: 0.87, blue: 0.9)).frame(
                width: CGFloat(w), height: 5)
            }
          }
          VStack(alignment: .leading, spacing: 11) {
            RoundedRectangle(cornerRadius: 3).fill(ink).frame(width: 64, height: 6)
            HStack(alignment: .bottom, spacing: 5) {
              ForEach([9, 17, 12, 20, 29, 23, 36], id: \.self) { h in
                RoundedRectangle(cornerRadius: 2).fill(
                  h == 36 ? red : Color(red: 0.98, green: 0.69, blue: 0.65)
                )
                .frame(width: 7, height: CGFloat(h))
              }
            }.padding(.horizontal, 5)
          }
        }.padding(.top, 12)
      }.padding(.horizontal, 12)
      RoundedRectangle(cornerRadius: 4).stroke(red, lineWidth: 2.2).frame(width: 95, height: 50)
        .offset(x: 55, y: 48)
      Circle().fill(red).frame(width: 19, height: 19)
        .overlay(Text("1").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)).offset(
          x: 46, y: 39)
      ZStack {
        Image(systemName: "cursorarrow").font(.system(size: 27, weight: .black)).foregroundStyle(
          .white)
        Image(systemName: "cursorarrow").font(.system(size: 23, weight: .bold)).foregroundStyle(ink)
      }.offset(x: 136, y: 85).shadow(color: .black.opacity(0.15), radius: 2, y: 1)
    }.frame(width: 169, height: 112).rotationEffect(.degrees(-5)).accessibilityHidden(true)
  }
}

private struct FeatureRow: View {
  var icon: String
  var title: String
  var detail: String
  var on: Bool
  var action: () -> Void
  var body: some View {
    HStack(spacing: 14) {
      Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(
        on ? red : subtle
      ).frame(width: 23)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.system(size: 14, weight: .semibold))
        Text(detail).font(.system(size: 12)).foregroundStyle(subtle).fixedSize(
          horizontal: false, vertical: true)
      }
      Spacer(minLength: 6)
      Toggle(title, isOn: Binding(get: { on }, set: { _ in action() })).labelsHidden()
        .toggleStyle(.switch).controlSize(.small).tint(red)
    }.frame(minHeight: 50)
  }
}

struct WelcomeView: View {
  @ObservedObject var state: WelcomeState
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 9) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 33, height: 33)
        Text("Redbox").font(.system(size: 20, weight: .bold, design: .rounded))
        Text("红框截图").font(.system(size: 13, weight: .medium)).foregroundStyle(subtle)
        Spacer()
        Button {
          state.send(.help)
        } label: {
          Label("使用指南", systemImage: "questionmark.circle").font(.system(size: 12))
        }.buttonStyle(.plain).foregroundStyle(subtle)
      }.padding(.bottom, 18)
      HStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 10) {
          Text("圈出你想问的地方").font(.system(size: 23, weight: .bold))
          Text("在截图上拖出红框，按回车选对话。\n也可以复制图片或保存到 Mac。")
            .font(.system(size: 13)).foregroundStyle(subtle).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
          Button {
            state.send(.sample)
          } label: {
            HStack(spacing: 4) {
              Text("用示例试一试")
              Image(systemName: "arrow.right")
            }
            .font(.system(size: 12, weight: .semibold))
          }.buttonStyle(.plain).foregroundStyle(red).padding(.top, 2)
        }
        Spacer(minLength: 9)
        MiniEditor()
      }.padding(.horizontal, 23).frame(height: 163)
        .background(
          LinearGradient(
            colors: [
              Color(red: 1, green: 0.96, blue: 0.945), Color(red: 1, green: 0.91, blue: 0.889),
            ],
            startPoint: .leading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18)
        )
      HStack(spacing: 10) {
        action("选择窗口", "macwindow", .pick, true)
        action("打开图片", "photo", .file, false)
        action("粘贴图片", "doc.on.clipboard", .clipboard, false)
      }.padding(.top, 16)
      Text("点菜单栏的虚线框图标，可随时截图或调整设置。")
        .foregroundStyle(subtle).font(.system(size: 12)).padding(.top, 12)
      HStack {
        Text("可选功能").font(.system(size: 13, weight: .bold)).foregroundStyle(subtle)
        Spacer()
        Button("管理权限") { state.send(.privacy) }.buttonStyle(.plain).foregroundStyle(subtle).font(
          .system(size: 12))
      }.padding(.top, 24).padding(.bottom, 5)
      VStack(spacing: 6) {
        FeatureRow(
          icon: "keyboard", title: "双 Option + 空格",
          detail: state.shortcut
            ? (state.screen ? "直接标注当前窗口。" : "将打开窗口选择器。可在设置里允许直接截图。") : "开启后可用快捷键截图，需要辅助功能权限。",
          on: state.shortcut
        ) { state.send(.shortcut) }
        Divider()
        FeatureRow(
          icon: "bubble.left.and.bubble.right", title: "粘贴到所选对话",
          detail: state.paste ? "仅在确认输入框后粘贴，发送由你决定。" : "关闭时仍可选择对话，按 ⌘V 粘贴。", on: state.paste
        ) { state.send(.paste) }
        Divider()
        FeatureRow(
          icon: "eye", title: state.tracking ? "眼动已开启 · 摄像头使用中" : "眼动辅助 · 实验版",
          detail: state.tracking ? state.report : "仅开启后使用内置摄像头，按 G 确认画框。",
          on: state.tracking || state.pending
        ) { state.send(.gaze) }
      }.padding(.horizontal, 15).padding(.vertical, 11)
        .background(
          Color(red: 0.971, green: 0.974, blue: 0.98), in: RoundedRectangle(cornerRadius: 14))
      if !state.message.isEmpty {
        Text(state.message).font(.system(size: 12, weight: .medium)).foregroundStyle(red)
          .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
      }
      HStack(spacing: 6) {
        Image(systemName: "lock.shield")
        Text("图片在本机处理，Redbox 不会自动发送。")
        Spacer()
        Button("退出 Redbox") { state.send(.quit) }.buttonStyle(.plain)
      }.font(.system(size: 11.5)).foregroundStyle(subtle).padding(.top, 17)
    }.padding(.horizontal, 26).padding(.top, 33).padding(.bottom, 22)
      .frame(width: 530).foregroundStyle(ink).background(.white).preferredColorScheme(.light)
  }
  private func action(_ label: String, _ symbol: String, _ action: RedboxAction, _ primary: Bool)
    -> some View
  {
    Button {
      state.send(action)
    } label: {
      HStack(spacing: 7) {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium))
        Text(label).font(.system(size: 14, weight: .semibold))
      }.frame(maxWidth: .infinity, minHeight: 42)
        .foregroundStyle(primary ? .white : ink)
        .background(primary ? red : Color.white, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10).stroke(
            primary ? .clear : Color.black.opacity(0.13), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
