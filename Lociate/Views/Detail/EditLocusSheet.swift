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
    @State private var showDiscardConfirmation = false

    init(viewModel: LocusDetailViewModel) {
        self.viewModel = viewModel
        _editedTranscription = State(initialValue: viewModel.locus.transcription)
        _selectedCategory = State(initialValue: viewModel.locus.category)
        _isShared = State(initialValue: viewModel.locus.isShared)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    TitledBlock(title: String(localized: "Transcription")) {
                        TextEditor(text: $editedTranscription)
                            .font(.body)
                            .foregroundStyle(Palette.ink)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 140)
                            .padding(Space.xs)
                            .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                            .accessibilityLabel(String(localized: "Transcription"))
                    }

                    TitledBlock(title: String(localized: "Category")) {
                        CategoryPicker(selection: $selectedCategory)
                    }

                    // Share with family toggle
                    if viewModel.locus.isMine, let householdName = households.first?.name {
                        ShareWithFamilyToggle(
                            isShared: $isShared,
                            householdName: householdName
                        )
                    }

                    // Re-record option
                    reRecordSection
                }
                .padding(Space.md)
            }
            .onPaper()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(String(localized: "Edit Voice Note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        if hasChanges {
                            showDiscardConfirmation = true
                        } else {
                            dismiss()
                        }
                    }
                    .confirmationDialog(
                        String(localized: "Discard changes?"),
                        isPresented: $showDiscardConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button(String(localized: "Discard Changes"), role: .destructive) {
                            dismiss()
                        }
                        Button(String(localized: "Keep Editing"), role: .cancel) {}
                    } message: {
                        Text(String(localized: "Your edits to this note haven't been saved."))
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
        // A swipe down would throw the edits away without asking; Cancel asks instead.
        .interactiveDismissDisabled(hasChanges)
        // The re-recorder on top is also unsaved work.
        .makesWayForLinks(hasUnsavedWork: hasChanges || showReRecordSheet)
    }

    // MARK: - Re-record Section

    private var reRecordSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Button {
                showReRecordConfirmation = true
            } label: {
                Label(String(localized: "Re-record Audio"), systemImage: "mic.fill")
            }
            .buttonStyle(.secondary)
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
                                newTranscription: transcription,
                                category: selectedCategory,
                                sharing: chosenSharing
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
                .font(.footnote)
                .foregroundStyle(Palette.inkSecondary)
        }
    }

    // MARK: - Save

    private var hasChanges: Bool {
        editedTranscription != viewModel.locus.transcription
            || selectedCategory != viewModel.locus.category
            || isShared != viewModel.locus.isShared
    }

    private var chosenSharing: LocusRepository.Sharing {
        guard isShared != viewModel.locus.isShared else { return .unchanged }
        return LocusRepository.Sharing(
            isShared: isShared,
            household: households.first,
            author: authService.currentUser
        ) ?? .unchanged
    }

    private func save() {
        let edit = LocusRepository.Edit(
            category: selectedCategory,
            transcription: editedTranscription,
            sharing: chosenSharing
        )
        if viewModel.applyEdits(edit) {
            dismiss()
        }
    }
}
