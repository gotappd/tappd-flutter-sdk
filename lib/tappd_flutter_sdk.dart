/// Tappd SDK for Flutter.
///
/// Firebase push helpers live in `package:tappd_flutter_sdk/firebase.dart`.
library;

export 'src/api_client.dart' show TappdApiClient, TappdHttpException;
export 'src/config.dart';
export 'src/iam/iam_manager.dart'
    show
        TappdInAppMessages,
        TappdInAppMessage,
        TappdInAppMessageSettings,
        TappdMessageRenderCallback,
        TappdLinkHandler;
export 'src/iam/iam_games.dart' show IamGameResult;
export 'src/iam/widgets/iam_host.dart';
export 'src/iam/widgets/message_view.dart' show IamMessageView, IamDismiss;
export 'src/iam/widgets/html_block.dart' show IamHtmlBuilder;
export 'src/device_info.dart'
    show TappdDeviceInfo, TappdDeviceInfoProvider, PlatformDeviceInfoProvider;
export 'src/geofencing.dart'
    show
        TappdGeofence,
        TappdGeofenceList,
        TappdGeofenceMonitor,
        TappdGeofenceTrigger,
        TappdGeofencing,
        TappdLatLng,
        tappdDistanceMeters;
export 'src/navigator_observer.dart';
export 'src/push_binding.dart';
export 'src/push_message.dart';
export 'src/request_queue.dart' show DeliveryResult, DeliveryStatus;
export 'src/storage.dart'
    show
        TappdStorage,
        ReloadableStorage,
        SharedPreferencesStorage,
        MemoryStorage;
export 'src/tappd_sdk.dart';
export 'src/version.dart' show sdkVersion;
