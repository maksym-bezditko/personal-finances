import SwiftUI

enum SpendingCategory: String, CaseIterable, Codable, Identifiable {
    case groceries, restaurants, transport, shopping, utilities, subscriptions, entertainment
    case sport, health, beauty, travel, education, gifts, home, business, transfers, cash, income, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .groceries: "Продукти"
        case .restaurants: "Кафе й ресторани"
        case .transport: "Транспорт і пальне"
        case .shopping: "Покупки"
        case .utilities: "Комуналка й зв'язок"
        case .subscriptions: "Підписки"
        case .entertainment: "Розваги"
        case .sport: "Спорт"
        case .health: "Здоров'я"
        case .beauty: "Краса й догляд"
        case .travel: "Подорожі"
        case .education: "Освіта"
        case .gifts: "Подарунки й донати"
        case .home: "Дім"
        case .business: "Бізнес-витрати"
        case .transfers: "Перекази"
        case .cash: "Готівка"
        case .income: "Доходи"
        case .other: "Інше"
        }
    }

    var symbol: String {
        switch self {
        case .groceries: "cart"
        case .restaurants: "fork.knife"
        case .transport: "car"
        case .shopping: "bag"
        case .utilities: "bolt"
        case .subscriptions: "repeat"
        case .entertainment: "popcorn"
        case .sport: "figure.run"
        case .health: "cross.case"
        case .beauty: "sparkles"
        case .travel: "airplane"
        case .education: "book"
        case .gifts: "gift"
        case .home: "house"
        case .business: "briefcase"
        case .transfers: "arrow.left.arrow.right"
        case .cash: "banknote"
        case .income: "arrow.down.circle"
        case .other: "square.grid.2x2"
        }
    }

    var color: Color {
        switch self {
        case .groceries: .green
        case .restaurants: .orange
        case .transport: .blue
        case .shopping: .pink
        case .utilities: .yellow
        case .subscriptions: Color(red: 0.55, green: 0.35, blue: 0.95)
        case .entertainment: .purple
        case .sport: Color(red: 1.0, green: 0.4, blue: 0.2)
        case .health: .red
        case .beauty: Color(red: 0.95, green: 0.5, blue: 0.75)
        case .travel: .cyan
        case .education: .indigo
        case .gifts: Color(red: 0.85, green: 0.2, blue: 0.4)
        case .home: Color(red: 0.6, green: 0.45, blue: 0.3)
        case .business: Color(red: 0.25, green: 0.4, blue: 0.55)
        case .transfers: .gray
        case .cash: .mint
        case .income: .teal
        case .other: .brown
        }
    }

    /// Maps a merchant category code (as sent by Monobank) to an app category.
    static func from(mcc: Int, amount: Decimal) -> SpendingCategory {
        switch mcc {
        case 5411, 5412, 5422, 5441, 5451, 5462, 5499: return .groceries
        case 5811...5814: return .restaurants
        case 4111, 4121, 4131, 4784, 5541, 5542, 7523, 7512: return .transport
        case 4814, 4816, 4899, 4900: return .utilities
        case 5968, 5735: return .subscriptions
        case 7941, 7997, 5940, 5941, 5655: return .sport
        case 5122, 5912, 8011...8099: return .health
        case 7230, 7298, 5977: return .beauty
        case 8398, 8661, 5947, 5992: return .gifts
        case 5200, 5211, 5712, 5719, 5722, 5251: return .home
        case 3000...3999, 4411, 4511, 4722, 7011: return .travel
        case 5815, 5816, 5817, 5818, 7832, 7841, 7922, 7991, 7994, 7996: return .entertainment
        case 8211...8299: return .education
        case 4829, 6012, 6538, 6540: return .transfers
        case 6010, 6011: return .cash
        default: break
        }
        if amount > 0 { return .income }
        if (5000...5999).contains(mcc) { return .shopping }
        return .other
    }
}
