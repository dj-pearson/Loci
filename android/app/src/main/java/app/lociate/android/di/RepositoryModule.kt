package app.lociate.android.di

import app.lociate.android.data.remote.api.AuthGateway
import app.lociate.android.data.remote.api.EdgeApi
import app.lociate.android.data.remote.api.HouseholdRemote
import app.lociate.android.data.remote.api.ProfileRemote
import app.lociate.android.data.remote.api.SupabaseAuthGateway
import app.lociate.android.data.remote.api.SupabaseEdgeApi
import app.lociate.android.data.remote.api.SupabaseHouseholdRemote
import app.lociate.android.data.remote.api.SupabaseProfileRemote
import app.lociate.android.data.remote.api.SupabaseSyncRemote
import app.lociate.android.data.remote.api.SyncRemote
import app.lociate.android.data.repository.LocusRepositoryImpl
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AndroidDeviceInfoProvider
import app.lociate.android.service.DeviceInfoProvider
import app.lociate.android.service.FirebasePushTokens
import app.lociate.android.service.PushTokens
import app.lociate.android.service.RevenueCatStore
import app.lociate.android.service.Store
import dagger.Binds
import dagger.Module
import dagger.hilt.InstallIn
import dagger.hilt.components.SingletonComponent
import javax.inject.Singleton

@Module
@InstallIn(SingletonComponent::class)
abstract class RepositoryModule {

    @Binds
    @Singleton
    abstract fun bindLocusRepository(impl: LocusRepositoryImpl): LocusRepository

    /** US-312: behind an interface so the sign-in rules are testable without a server. */
    @Binds
    @Singleton
    abstract fun bindAuthGateway(impl: SupabaseAuthGateway): AuthGateway

    @Binds
    @Singleton
    abstract fun bindSyncRemote(impl: SupabaseSyncRemote): SyncRemote

    @Binds
    @Singleton
    abstract fun bindHouseholdRemote(impl: SupabaseHouseholdRemote): HouseholdRemote

    @Binds
    @Singleton
    abstract fun bindProfileRemote(impl: SupabaseProfileRemote): ProfileRemote

    @Binds
    @Singleton
    abstract fun bindPushTokens(impl: FirebasePushTokens): PushTokens

    @Binds
    @Singleton
    abstract fun bindEdgeApi(impl: SupabaseEdgeApi): EdgeApi

    /** US-328: behind an interface so purchases and tier gates are testable without Google Play. */
    @Binds
    @Singleton
    abstract fun bindStore(impl: RevenueCatStore): Store

    /**
     * US-216: behind an interface so SecurityAuditLogger is testable on the JVM —
     * android.os.Build is not readable outside an Android runtime.
     */
    @Binds
    @Singleton
    abstract fun bindDeviceInfoProvider(impl: AndroidDeviceInfoProvider): DeviceInfoProvider
}
