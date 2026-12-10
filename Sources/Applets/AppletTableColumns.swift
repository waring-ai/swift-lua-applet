import SwiftUI

/// The columns the person hid and moved in each table that lets them, by table id. The session keeps it, so the
/// layout outlives the table's view, as when the person switches tabs and back.
@MainActor @Observable
final class AppletTableColumns {
    private var customizations: [String: TableColumnCustomization<AppletTableRow>] = [:]

    /// The layout of the table with id `table`, for SwiftUI's `Table` to read and change.
    func binding(for table: String) -> Binding<TableColumnCustomization<AppletTableRow>> {
        Binding(
            get: { self.customizations[table] ?? TableColumnCustomization() },
            set: { self.customizations[table] = $0 }
        )
    }
}
