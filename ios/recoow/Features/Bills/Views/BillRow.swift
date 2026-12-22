import SwiftUI

struct BillRow: View {
    let bill: BillRecord
    let billImageTransition: Namespace.ID?

    init(bill: BillRecord, billImageTransition: Namespace.ID? = nil) {
        self.bill = bill
        self.billImageTransition = billImageTransition
    }

    var body: some View {
        HStack(spacing: 12) {
            thumbnail

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(bill.title)
                        .font(AppDesign.rowTitleFont)
                        .lineLimit(2)

                    Spacer(minLength: 8)

                    Text(bill.displayAmount)
                        .font(AppDesign.rowTitleFont)
                        .strikethrough(bill.isVoided)
                        .foregroundStyle(bill.billType.amountTint)
                }

                BillMetadataLineView(bill: bill)

                Text(AppFormatters.dateTime(milliseconds: bill.occurredAt))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var thumbnail: some View {
        if bill.hasImage {
            if let billImageTransition {
                PhotoThumbnailView(imageReference: bill.imageReference, systemImage: "receipt.fill", size: AppDesign.listIconSize)
                    .matchedTransitionSource(id: bill.id, in: billImageTransition)
            } else {
                PhotoThumbnailView(imageReference: bill.imageReference, systemImage: "receipt.fill", size: AppDesign.listIconSize)
            }
        } else {
            BillIconView(bill: bill, size: AppDesign.listIconSize)
        }
    }
}
