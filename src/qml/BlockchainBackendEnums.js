.pragma library

// Enum constants mirrored from upstream BlockchainBackend.rep so QML views
// work in flat lcn-pkg packages without a separate QtRO replica plugin.

// BlockchainStatus
var NotStarted = 0;
var Starting = 1;
var Running = 2;
var Stopping = 3;
var Stopped = 4;
var Error = 5;

// BlendRole
var Unknown = 0;
var Edge = 1;
var Core = 2;
var Inactive = 3;

// ConfigState
var ConfigUnknown = 0;
var ConfigOk = 1;
var ConfigStale = 2;
var ConfigUnreadable = 3;
var ConfigKeystoreMissing = 4;
var ConfigNewer = 5;
