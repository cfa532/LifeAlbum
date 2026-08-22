((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const ALLOWED_ACTIONS = ["view", "modify", "publish", "delete", "manage_access"]
    const ALLOWED_RESOURCE_KINDS = ["drive", "folder", "file", "mimei"]

    function requestIdOf(value) {
        if (value && typeof value.request_id === "string" && value.request_id.length > 0 && value.request_id.length <= 128) {
            return value.request_id
        }
        return "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000)
    }

    function response(success, requestId, data, error) {
        const result = {
            success: success,
            api_version: API_VERSION,
            request_id: requestId,
            server_time: new Date().toISOString()
        }
        if (success) {
            result.data = data
        } else {
            result.error = error
        }
        return result
    }

    function hasValue(values, value) {
        return values.indexOf(value) >= 0
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const requestedVersion = safeRequest.api_version || safeRequest.version || API_VERSION

    if (requestedVersion !== API_VERSION) {
        return response(false, requestId, null, {
            code: "lifedrive.api.unsupported_version",
            message_key: "error.api.unsupported_version",
            retryable: false,
            details: { supported_versions: [API_VERSION] }
        })
    }

    const action = typeof safeRequest.action === "string" ? safeRequest.action : ""
    const resourceKind = typeof safeRequest.resource_kind === "string" ? safeRequest.resource_kind : ""

    if (!hasValue(ALLOWED_ACTIONS, action) || !hasValue(ALLOWED_RESOURCE_KINDS, resourceKind)) {
        return response(false, requestId, null, {
            code: "lifedrive.request.invalid_authorization_scope",
            message_key: "error.request.invalid_authorization_scope",
            retryable: false
        })
    }

    if (typeof lapi !== "undefined" && lapi && typeof lapi.Debug === "function") {
        lapi.Debug("LifeDrive access denied while compatibility bootstrap is incomplete: request_id=%s action=%s resource_kind=%s", requestId, action, resourceKind)
    }

    return response(true, requestId, {
        allowed: false,
        decision: "deny",
        reason_code: "lifedrive.security.compatibility_bootstrap_required",
        security_backend: "compatibility-bootstrap/v1",
        action: action,
        resource_kind: resourceKind
    }, null)
})(request, args)

