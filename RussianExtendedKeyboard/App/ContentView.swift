import SwiftUI

struct ContentView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    content
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
            .navigationTitle("Клавиатура")
        }
    }

    private var content: some View {
        VStack(spacing: 28) {
            Image(systemName: "keyboard")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(.blue)

            VStack(spacing: 10) {
                Text("Русская+")
                    .font(.largeTitle.bold())
                Text("Русская клавиатура с буквами ө, ү и символом ₮")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }

            VStack(alignment: .leading, spacing: 16) {
                instruction(1, "Откройте Настройки → Основные → Клавиатура")
                instruction(2, "Выберите «Клавиатуры» и «Новые клавиатуры»")
                instruction(3, "Добавьте «Русская+»")
                instruction(4, "Включите «Полный доступ», чтобы работала вибрация")
                instruction(5, "Удерживайте о, у или ₽, чтобы ввести ө, ү или ₮")
            }
            .padding(22)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))

            Button("Открыть настройки") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            NavigationLink("Конфиденциальность") {
                PrivacyView()
            }
        }
    }

    private func instruction(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.blue, in: Circle())
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PrivacyView: View {
    var body: some View {
        List {
            Section {
                Text("Русская+ не собирает, не сохраняет и не передаёт введённый текст или другие персональные данные.")
                Text("Клавиатура работает без подключения к интернету. В приложении нет аналитики, рекламы и сторонних SDK.")
            } header: {
                Text("Ваши данные")
            }

            Section {
                Text("Полный доступ не обязателен для ввода текста. Его можно включить только для тактильного отклика клавиш и в любой момент отключить в Настройках.")
                Text("Даже при полном доступе приложение не использует сеть и не передаёт нажатия клавиш.")
            } header: {
                Text("Полный доступ")
            }
        }
        .navigationTitle("Конфиденциальность")
        .navigationBarTitleDisplayMode(.inline)
    }
}
