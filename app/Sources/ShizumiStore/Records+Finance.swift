import GRDB
import ShizumiCore

// MARK: - Finance (migration 006)

extension RevenueCategory: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "revenueCategory"
}

extension FinancialSource: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "financialSource"
}

extension FinancialAgreement: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "financialAgreement"
}

extension AgreementRevision: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "agreementRevision"
}

extension RecurrenceRule: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "recurrenceRule"
}

extension Receivable: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "receivable"
}

extension Payment: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "payment"
}

extension PaymentAllocation: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "paymentAllocation"
}

extension Refund: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "refund"
}

extension PaymentRevision: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "paymentRevision"
}

extension PaymentAttachment: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "paymentAttachment"
}

extension NetWorthItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "netWorthItem"
}

extension NetWorthSnapshot: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "netWorthSnapshot"
}

// MARK: - Advanced finance (migration 012)

extension Movement: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "movement"
}

extension ExchangeRate: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "exchangeRate"
}
