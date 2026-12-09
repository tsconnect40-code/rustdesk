// tsconnect build: receive-only install mode.
//
// A PC installed as "receive only" keeps its settings locked until an
// account (given out by the admin) is logged in on it.
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';

const kTsReceiveOnly = 'ts-receive-only';

bool get tsReceiveOnly => bind.mainGetOptionSync(key: kTsReceiveOnly) == 'Y';

/// Settings are locked on a receive-only PC while nobody is logged in.
bool get tsLocked => tsReceiveOnly && !gFFI.userModel.isLogin;

/// Black out the remote PC's screen whenever this PC controls it.
const kTsAutoPrivacy = 'ts-auto-privacy';

/// Keep the account logged in after the program exits.
/// Off (default): logged out when TS원격 closes.
const kTsAutoLogin = 'ts-auto-login';

/// Last account name, to prefill the login box after a logout.
const kTsLastUser = 'ts-last-user';

/// Show the small "someone connected / session ended" notification on this
/// (receiving) PC. Off by default: no toast unless the user turns it on.
const kTsConnectNotify = 'ts-connect-notify';

/// Keep the connection manager window hidden on this (receiving) PC unless a
/// connection waits for "accept" (see ServerModel). Windows: the tray menu
/// "연결 관리 창 열기" brings it up to disconnect.
const kTsQuietCm = true;

/// The address book's "web console" link opens the API server root, which on
/// our server is the admin login - not useful to users, so it is hidden.
const kTsWebConsole = false;

bool tsLocalFlag(String key) => bind.mainGetLocalOption(key: key) == 'Y';
Future<void> tsSetLocalFlag(String key, bool v) =>
    bind.mainSetLocalOption(key: key, value: v ? 'Y' : 'N');
