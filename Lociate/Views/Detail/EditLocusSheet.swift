import SwiftData
import SwiftUI

/// The edit sheet for a note that has no detail screen open. Owns its view model.
struct EditLocusScreen: View {
    @State private var viewModel: LocusDetailViewModel

    init(locus: Locus, modelContext: ModelContext) {
        _viewModel = State(initialValue: LocusDetailViewModel(locus: locus, modelContext: modelContext))
    }

    var body: some View {
        EditLocusSheet(viewModel: viewModel)
    }
}

struct EditLocusSheet: View {
    @Bindable var viewModel: LocusDetailViewModel
    @Query private var households: [Household]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthService.self) private var authService
    @Environment(LocationService.self) private var locationService
    @Environment(SubscriptionService.self) private var subscriptionService

    @State private var editedTranscription: String
    @State private var selectedCategory: LocusCategory
    @State private var isShared: Bool
    @State private var showReRecordConfirmation = false
    @State private var showReRecordSheet = false
    @State private var reRecordViewModel: RecordViewModel?

    init(viewModel: LocusDetailViewModel) {
        self.viewModel = viewModel
        _editedTranscription = State(initialValue: viewModel.locus.transcription)
        _selectedCategory = State(initialValue: viewModel.locus.category)
        _isShared = State(initialValue: viewModel.locus.isShared)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    // Category picker
                    categorySection

                    // Transcription editor
                    transcriptionSection

                    // Share with family toggle
                    if let householdName = households.first?.name {
                        ShareWithFamilyToggle(
                            isShared: $isShared,
                            householdName: householdName
                        )
                    }

                    // Re-record option
                    reRecordSection
                }
                .padding(Theme.Spacing.md)
            }
            .navigationTitle(String(localized: "Edit Voice Note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) {
                        save()
                    }
                    .fontWeight(.semibold)
                    .disabled(!hasChanges)
                }
            }
            .alert(
                String(localized: "Error"),
                isPresented: .init(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.clearError() } }
                )
            ) {
                Button(String(localized: "OK")) { viewModel.clearError() }
            } message: {
                if let error = viewModel.errorMessage {
                    Text(error)
                }
            }
        }
        // The re-recorder on top is also unsaved work.
        .makesWayForLinks(hasUnsavedWork: hasChanges || showReRecordSheet)
    }

    // MARK: - Category Section

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(String(localized: "Category"))
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.textSecondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LocusCategory.allCases) { category in
                        let isSelected = selectedCategory == category

                        Button {
                            selectedCategory = category
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: category.systemImageName)
                                    .font(.caption2.weight(.semibold))
                                    .imageScale(.small)
                                Text(category.displayName)
                                    .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(isSelected ? category.color : Theme.surface)
                            )
                            .foregroundStyle(isSelected ? .white : Theme.textPrimary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Transcription Section

    private var transcriptionSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(String(localized: "Transcription"))
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.textSecondary)

            TextEditor(text: $editedTranscription)
                .font(Theme.Typography.body)
                .frame(minHeight: 120)
                .padding(8)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
                .scrollContentBackground(.hidden)
        }
    }

    // MARK: - Re-record Section

    private var reRecordSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Button {
                showReRecordConfirmation = true
            } label: {
                HStack {
                    Image(systemName: "mic.badge.plus")
                    Text(String(localized: "Re-record Audio"))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
            }
            .confirmationDialog(
                String(localized: "Re-record Audio"),
                isPresented: $showReRecordConfirmation,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Replace Recording"), role: .destructive) {
                    reRecordViewModel = RecordViewModel(
                        modelContext: modelContext,
                        subscriptionService: subscriptionService,
                        locationService: locationService,
                        isReplacement: true
                    )
                    showReRecordSheet = true
                }
            } message: {
                Text(String(localized: "This will replace the current audio recording. This cannot be undone."))
            }
            .sheet(isPresented: $showReRecordSheet, onDismiss: {
                reRecordViewModel = nil
            }, content: {
                if let vm = reRecordViewModel {
                    ReRecordView(
                        recordViewModel: vm,
                        onSave: { audioURL, transcription in
                            guard viewModel.replaceAudio(
                                newFileURL: audioURL,
                                newTranscription: transcription
                            ) else {
                                // The re-record screen on top reports it.
                                viewModel.clearError()
                                return false
                            }
                            showReRecordSheet = false
                            editedTranscription = transcription
                            dismiss()
                            return true
                        },
                        onCancel: {
                            showReRecordSheet = false
                        }
                    )
                }
            })

            Text(String(localized: "Replaces the existing recording and transcription."))
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    // MARK: - Save

    private var hasChanges: Bool {
        editedTranscription != viewModel.locus.transcription
            || selectedCategory != viewModel.locus.category
            || isShared != viewModel.locus.isShared
    }

    private func save() {
        var sharing = LocusRepository.Sharing.unchanged
        if isShared != viewModel.locus.isShared {
            sharing = LocusRepository.Sharing(
                isShared: isShared,
                household: households.first,
                author: authService.currentUser
            ) ?? .unchanged
        }
        let edit = LocusRepository.Edit(
            category: selectedCategory,
            transcription: editedTranscription,
            sharing: sharing
        )
        if viewModel.applyEdits(edit) {
            dismiss()
        }
    }
}
