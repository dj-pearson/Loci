package app.lociate.android.di

import android.content.Context
import app.lociate.android.data.remote.SecureCodeVerifierCache
import app.lociate.android.data.remote.SecureSessionManager
import app.lociate.android.service.AudioCacheManager
import app.lociate.android.service.AudioPlayerService
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.BillingService
import app.lociate.android.service.LocationService
import app.lociate.android.service.OnDeviceSpeechEngine
import app.lociate.android.service.SpeechRecognitionService
import app.lociate.android.util.HapticManager
import app.lociate.android.util.LoginAttemptTracker
import app.lociate.android.util.NetworkMonitor
import app.lociate.android.util.SecurePreferences
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.location.GeofencingClient
import com.google.android.gms.location.LocationServices
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import javax.inject.Singleton

@Module
@InstallIn(SingletonComponent::class)
object AppModule {

    @Provides
    @Singleton
    fun provideFusedLocationClient(@ApplicationContext context: Context): FusedLocationProviderClient =
        LocationServices.getFusedLocationProviderClient(context)

    @Provides
    @Singleton
    fun provideGeofencingClient(@ApplicationContext context: Context): GeofencingClient =
        LocationServices.getGeofencingClient(context)

    @Provides
    @Singleton
    fun provideLocationService(
        @ApplicationContext context: Context,
        fusedLocationClient: FusedLocationProviderClient
    ): LocationService = LocationService(context, fusedLocationClient)

    @Provides
    @Singleton
    fun provideAudioRecorderService(
        @ApplicationContext context: Context
    ): AudioRecorderService = AudioRecorderService(context)

    @Provides
    @Singleton
    fun provideAudioPlayerService(
        @ApplicationContext context: Context
    ): AudioPlayerService = AudioPlayerService(context)

    @Provides
    @Singleton
    fun provideSpeechRecognitionService(
        @ApplicationContext context: Context
    ): SpeechRecognitionService = SpeechRecognitionService(OnDeviceSpeechEngine(context))

    @Provides
    @Singleton
    fun provideNetworkMonitor(
        @ApplicationContext context: Context
    ): NetworkMonitor = NetworkMonitor(context)

    @Provides
    @Singleton
    fun provideSecurePreferences(
        @ApplicationContext context: Context
    ): SecurePreferences = SecurePreferences(context)

    @Provides
    @Singleton
    fun provideSecureSessionManager(
        securePreferences: SecurePreferences
    ): SecureSessionManager = SecureSessionManager(securePreferences)

    @Provides
    @Singleton
    fun provideSecureCodeVerifierCache(
        securePreferences: SecurePreferences
    ): SecureCodeVerifierCache = SecureCodeVerifierCache(securePreferences)

    @Provides
    @Singleton
    fun provideLoginAttemptTracker(
        securePreferences: SecurePreferences
    ): LoginAttemptTracker = LoginAttemptTracker(securePreferences)

    @Provides
    @Singleton
    fun provideHapticManager(
        @ApplicationContext context: Context
    ): HapticManager = HapticManager(context)

    @Provides
    @Singleton
    fun provideAudioCacheManager(
        @ApplicationContext context: Context
    ): AudioCacheManager = AudioCacheManager(context)

    @Provides
    @Singleton
    fun provideBillingService(
        @ApplicationContext context: Context
    ): BillingService = BillingService(context)
}
