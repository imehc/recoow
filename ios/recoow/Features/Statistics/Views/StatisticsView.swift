import SwiftUI

private enum StatisticsNavigationRoute: Hashable {
    case history
}

struct StatisticsView: View {
    @Environment(AppContainer.self) private var container
    @State private var viewModel: StatisticsViewModel?
    @State private var billsViewModel: BillsViewModel?
    @Binding private var tabBarVisibility: Visibility

    init(tabBarVisibility: Binding<Visibility> = .constant(.visible)) {
        _tabBarVisibility = tabBarVisibility
    }

    var body: some View {
        let language = container.appPreferences.language

        Group {
            if let viewModel {
                StatisticsContent(
                    viewModel: viewModel,
                    billsViewModel: billsViewModel,
                    tabBarVisibility: $tabBarVisibility
                )
            } else {
                ProgressView("正在加载")
            }
        }
        .navigationTitle(AppLocalization.string("统计", language: language))
        .appNavigationStyle()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: StatisticsNavigationRoute.history) {
                    Image(systemName: "clock")
                }
                .accessibilityLabel(AppLocalization.string("历史", language: language))
            }
        }
        .navigationDestination(for: StatisticsNavigationRoute.self) { route in
            switch route {
            case .history:
                TrackHistoryView()
            }
        }
        .task {
            guard viewModel == nil else { return }

            // 仅创建实例，待打开账单统计明细时再开始观察全量账单，避免统计页重复订阅全表。
            billsViewModel = container.makeBillsViewModel()

            let model = container.makeStatisticsViewModel()
            model.startObserving()
            viewModel = model
        }
    }
}

#Preview {
    NavigationStack {
        StatisticsView()
            .environment(AppContainer.preview)
    }
}
