((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_EXT = "lifedrive.app-drive/v1"
    const DRIVE_MARK = "lifeDrive"
    const FILE_TYPE = 1
    const DRIVE_RIGHT = 0x07276704
    const ALLOWED_ACTIONS = ["view", "modify", "publish", "delete", "manage_access"]
    const ALLOWED_RESOURCE_KINDS = ["drive", "folder", "file", "mimei"]

    function requestIdOf(value) {
        return value && typeof value.request_id === "string" && value.request_id.length > 0 && value.request_id.length <= 128
            ? value.request_id
            : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000)
    }

    function response(success, requestId, data, error) {
        const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }
        if (success) result.data = data
        else result.error = error
        return result
    }

    function hasValue(values, value) {
        return values.indexOf(value) >= 0
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const requestedVersion = safeRequest.api_version || safeRequest.version || API_VERSION
    const appId = typeof safeRequest.aid === "string" && safeRequest.aid.length > 0 && safeRequest.aid.length <= 128 ? safeRequest.aid : ""
    const suppliedSid = typeof safeRequest.owner_sid === "string" && safeRequest.owner_sid.length > 0 ? safeRequest.owner_sid : safeRequest.sid
    const callerSid = typeof suppliedSid === "string" && suppliedSid.length > 0 && suppliedSid.length <= 1024 ? suppliedSid : ""
    const action = typeof safeRequest.action === "string" ? safeRequest.action : ""
    const resourceKind = typeof safeRequest.resource_kind === "string" ? safeRequest.resource_kind : ""

    if (requestedVersion !== API_VERSION) {
        return response(false, requestId, null, { code: "lifedrive.api.unsupported_version", message_key: "error.api.unsupported_version", retryable: false, details: { supported_versions: [API_VERSION] } })
    }
    if (!appId || !hasValue(ALLOWED_ACTIONS, action) || !hasValue(ALLOWED_RESOURCE_KINDS, resourceKind)) {
        return response(false, requestId, null, { code: "lifedrive.request.invalid_authorization_scope", message_key: "error.request.invalid_authorization_scope", retryable: false })
    }
    if (!callerSid) {
        return response(true, requestId, { allowed: false, decision: "deny", reason_code: "lifedrive.auth.required", security_backend: "leither-native/v1", action: action, resource_kind: resourceKind }, null)
    }

    try {
        if (!lapi || typeof lapi.BELoginAsAuthor !== "function" || typeof lapi.MMCreate !== "function" || typeof lapi.MMOpen !== "function" || typeof lapi.GetVar !== "function") {
            return response(false, requestId, null, { code: "lifedrive.server.required_api_unavailable", message_key: "error.server.required_api_unavailable", retryable: false })
        }

        const authorSid = lapi.BELoginAsAuthor()
        const driveMid = lapi.MMCreate(authorSid, appId, DRIVE_EXT, DRIVE_MARK, FILE_TYPE, DRIVE_RIGHT)
        const requiredVersion = action === "view" ? "last" : "cur"
        lapi.MMOpen(callerSid, driveMid, requiredVersion)
        const uid = lapi.GetVar(callerSid, "userid")

        return response(true, requestId, {
            allowed: true,
            decision: "allow",
            reason_code: "lifedrive.security.native_mimei_right",
            security_backend: "leither-native/v1",
            action: action,
            resource_kind: resourceKind,
            uid: typeof uid === "string" ? uid : "",
            drive_mid: driveMid,
            required_version: requiredVersion
        }, null)
    } catch (error) {
        if (typeof lapi !== "undefined" && lapi && typeof lapi.Debug === "function") {
            lapi.Debug("LifeDrive native access denied: request_id=%s action=%s resource_kind=%s", requestId, action, resourceKind)
        }
        return response(true, requestId, {
            allowed: false,
            decision: "deny",
            reason_code: "lifedrive.security.permission_denied",
            security_backend: "leither-native/v1",
            action: action,
            resource_kind: resourceKind
        }, null)
    }
})(request, args)
