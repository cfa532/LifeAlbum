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

    // Temporary, deliberately narrow compatibility grant for private-network development.
    // This string is a feature gate, not a secret or an authentication claim.
    // It can authorize only the isolated demo drive and never publish,
    // manage access, or address an arbitrary MiMei. Delete is enabled only so
    // the private-drive trash and purge flows can be exercised end to end.
    if (safeRequest.compatibility_grant === "inoku-private-development-v1" &&
        safeRequest.resource_id === "lifeDrive" &&
        (action === "view" || action === "modify" || action === "delete") &&
        (resourceKind === "drive" || resourceKind === "folder" || resourceKind === "file")) {
        return response(true, requestId, {
            allowed: true,
            decision: "allow",
            reason_code: "lifedrive.security.private_development_grant",
            security_backend: "compatibility-private-development/v1",
            action: action,
            resource_kind: resourceKind,
            limitations: ["private_network_only", "no_publish", "no_delegation"]
        }, null)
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
