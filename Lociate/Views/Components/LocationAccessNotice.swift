import SwiftUI

extension LocationService {
    /// Does what `accessStep` calls for: a prompt while iOS still offers one, or the
    /// Settings app once it does not.
    func performAccessStep() {
        switch accessStep {
        case .askWhenInUse:
            requestWhenInUsePermission()
        case .askAlways:
            requestAlwaysPermission()
        case .openSettings:
            AppSettings.open()
        case .restricted, .complete:
            break
        }
    }

    /// The button for `accessStep`, or nil when there is nothing the user can do.
    var accessActionTitle: String? {
        switch accessStep {
        case .askWhenInUse:
            String(localized: "Turn On Location")
        case .askAlways:
            String(localized: "Allow Always")
        case .openSettings:
            String(localized: "Open Settings")
        case .restricted, .complete:
            nil
        }
    }

    /// What the current access means for alerts.
    var accessExplanation: String {
        if accessStep == .complete {
            return String(localized: "Alerts arrive when you return to a place, even with the app closed.")
        }
        if accessStep == .restricted {
            return String(localized: "Location is restricted on this iPhone, so alerts can't arrive.")
        }
        if isAuthorizedWhenInUse {
            return String(localized: "Alerts only arrive while Lociate is open. Set location to Always to get them any time.")
        }
        return String(localized: "Location is off, so Lociate can't tell when you return to a note.")
    }
}

/// Sits on the map while location access is short of what alerts need. Closing it hides
/// it until the access changes; Settings always shows the same state.
struct LocationAccessNotice: View {
    @Environment(LocationService.self) private var locationService
    @AppStorage("loci_location_notice_dismissed_for") private var dismissedStatus = -1

    private var status: Int {
        Int(locationService.authorizationStatus.rawValue)
    }

    var body: some View {
        if locationService.accessStep != .complete, dismissedStatus != status {
            HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                Image(systemName: "location.slash.fill")
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    Text(locationService.accessExplanation)
                        .font(.footnote)
                        .foregroundStyle(Theme.textPrimary)

                    if let title = locationService.accessActionTitle {
                        Button(title) {
                            locationService.performAccessStep()
                        }
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: 44)
                    }
                }

                Spacer(minLength: 0)

                Button {
                    dismissedStatus = status
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(String(localized: "Dismiss"))
            }
            .padding(.leading, Theme.Spacing.md)
            .padding(.top, Theme.Spacing.sm)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
        }
    }
}

/// The same state in Settings, where it cannot be dismissed.
struct LocationAccessSection: View {
    @Environment(LocationService.self) private var locationService

    var body: some View {
        Section {
            LabeledContent {
                Text(statusText)
            } label: {
                Label(String(localized: "Location Access"), systemImage: "location")
            }

            if let title = locationService.accessActionTitle {
                Button(title) {
                    locationService.performAccessStep()
                }
            }
        } header: {
            Text(String(localized: "Location"))
        } footer: {
            Text(locationService.accessExplanation)
        }
    }

    private var statusText: String {
        if locationService.isAuthorizedAlways {
            return String(localized: "Always")
        }
        if locationService.isAuthorizedWhenInUse {
            return String(localized: "While Using")
        }
        return String(localized: "Off")
    }
}
