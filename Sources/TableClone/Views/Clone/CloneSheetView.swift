import SwiftUI

/// The clone workflow sheet: configure → SQL preview & confirm → progress → result.
struct CloneSheetView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: CloneViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 560, height: 540)
        .interactiveDismissDisabled(viewModel.step == .running)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.doc")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Clone Table")
                    .font(.headline)
                Text("\(viewModel.sourceSession.config.name) · \(viewModel.sourceTable.displayPath)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            stepBadge
        }
        .padding(14)
    }

    private var stepBadge: some View {
        Text(stepTitle)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
            .foregroundStyle(Color.accentColor)
    }

    private var stepTitle: String {
        switch viewModel.step {
        case .configure: return "1 · Destination"
        case .preview: return "2 · Review SQL"
        case .running: return "3 · Cloning"
        case .finished: return "Done"
        }
    }

    @ViewBuilder private var content: some View {
        switch viewModel.step {
        case .configure: configureStep
        case .preview: previewStep
        case .running: progressStep
        case .finished: finishedStep
        }
    }

    // MARK: Step 1 — configure

    private var configureStep: some View {
        Form {
            Section("Destination") {
                Picker("Connection", selection: $viewModel.destinationConnectionID) {
                    ForEach(viewModel.compatibleDestinations) { config in
                        Text("\(config.name) (\(config.engine.displayName))").tag(config.id)
                    }
                }
                .onChange(of: viewModel.destinationConnectionID) {
                    Task { await viewModel.destinationChanged() }
                }

                if viewModel.isLoadingDestination {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Connecting to destination…").foregroundStyle(.secondary)
                    }
                } else if let config = viewModel.destinationConfig, config.engine != .sqlite {
                    Picker("Database", selection: $viewModel.destinationDatabase) {
                        ForEach(viewModel.destinationDatabases, id: \.self) { Text($0).tag($0) }
                    }
                    .onChange(of: viewModel.destinationDatabase) {
                        Task { await viewModel.databaseChanged() }
                    }
                    if config.engine == .postgresql {
                        Picker("Schema", selection: $viewModel.destinationSchema) {
                            ForEach(viewModel.destinationSchemas, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                TextField("New Table Name", text: $viewModel.destinationTableName)
            }

            Section("What to Clone") {
                Picker("Mode", selection: $viewModel.options.mode) {
                    ForEach(CloneMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if viewModel.options.mode.copiesStructure {
                    Toggle("Copy primary keys", isOn: $viewModel.options.copyPrimaryKeys)
                    Toggle("Copy indexes", isOn: $viewModel.options.copyIndexes)
                    Toggle("Copy foreign keys", isOn: $viewModel.options.copyForeignKeys)
                        .disabled(!viewModel.foreignKeysAvailable)
                        .help(viewModel.foreignKeysAvailable
                              ? "Recreate foreign key constraints on the destination table."
                              : "Foreign keys can only be copied between databases of the same engine.")
                }
                Toggle("Drop destination table if it exists", isOn: $viewModel.options.dropDestinationIfExists)
                if viewModel.options.mode == .dataOnly {
                    Toggle("Create destination table if missing", isOn: $viewModel.options.createDestinationIfMissing)
                }
            }

            if let message = viewModel.validationMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Step 2 — preview & confirm

    private var previewStep: some View {
        VStack(spacing: 0) {
            summaryGrid
                .padding(12)
            Divider()
            SQLPreviewView(sql: viewModel.previewSQL)
        }
    }

    private var summaryGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            summaryRow("Source", "\(viewModel.sourceSession.config.name) · \(viewModel.sourceTable.displayPath)")
            if let plan = viewModel.plan {
                summaryRow("Destination", "\(plan.destinationConnection.name) · \(plan.destinationTable.displayPath)")
            }
            summaryRow("Mode", viewModel.options.mode.displayName)
            if let rows = viewModel.estimatedRows, viewModel.options.mode.copiesData {
                summaryRow("Estimated rows", "≈\(rows.formatted())")
            }
        }
        .font(.callout)
    }

    private func summaryRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.medium)
        }
    }

    // MARK: Step 3 — progress

    private var progressStep: some View {
        VStack(spacing: 14) {
            Spacer()
            if let fraction = viewModel.progress.fraction {
                ProgressView(value: fraction) {
                    Text(viewModel.progress.phase.displayName)
                } currentValueLabel: {
                    Text("\(Int(fraction * 100))%")
                }
                .frame(maxWidth: 380)
            } else {
                ProgressView {
                    Text(viewModel.progress.phase.displayName)
                }
                .frame(maxWidth: 380)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text("Rows copied").foregroundStyle(.secondary)
                    Text(viewModel.progress.rowsCopied.formatted()).monospacedDigit()
                }
                if let total = viewModel.progress.totalRows {
                    GridRow {
                        Text("Total rows").foregroundStyle(.secondary)
                        Text("≈\(total.formatted())").monospacedDigit()
                    }
                }
                GridRow {
                    Text("Elapsed").foregroundStyle(.secondary)
                    Text(Duration.seconds(viewModel.progress.elapsed).formatted(.time(pattern: .minuteSecond)))
                        .monospacedDigit()
                }
                if let remaining = viewModel.progress.estimatedRemaining {
                    GridRow {
                        Text("Remaining").foregroundStyle(.secondary)
                        Text("≈" + Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond)))
                            .monospacedDigit()
                    }
                }
            }
            .font(.callout)
            Spacer()
        }
        .padding()
    }

    // MARK: Step 4 — result

    private var finishedStep: some View {
        VStack(spacing: 12) {
            Spacer()
            switch viewModel.progress.phase {
            case .cancelled:
                Image(systemName: "xmark.circle")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)
                Text("Clone Cancelled").font(.title3.weight(.semibold))
                Text("The destination may contain a partial copy.")
                    .foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 40))
                    .foregroundStyle(.red)
                Text("Clone Failed").font(.title3.weight(.semibold))
                if let message = viewModel.failureMessage {
                    Text(message)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
            default:
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 40))
                    .foregroundStyle(.green)
                Text("Clone Complete").font(.title3.weight(.semibold))
                if let summary = viewModel.summary {
                    Text("\(summary.rowsCopied.formatted()) rows copied in \(String(format: "%.1f", summary.elapsed))s")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding()
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            switch viewModel.step {
            case .configure:
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview SQL") { viewModel.showPreview() }
                    .keyboardShortcut(.defaultAction)
            case .preview:
                Button("Back") { viewModel.backToConfigure() }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start Clone") { viewModel.start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            case .running:
                Spacer()
                Button("Cancel Clone", role: .destructive) { viewModel.cancel() }
            case .finished:
                Spacer()
                Button("Close") {
                    viewModel.refreshDestinationExplorer()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }
}
