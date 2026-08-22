((request, args) => {
    "use strict"

    const API_VERSION = "v1"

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

    return response(true, requestId, {
        mode: "compatibility",
        backend_version: "compatibility-bootstrap/v1",
        status: "bootstrap_required",
        owner_device_proof: false,
        short_lived_sessions: false,
        delegated_access: false,
        native_leither_enforcement: false,
        protected_operations: "denied_until_configured",
        disclosure_key: "security.compatibility.bootstrap_required"
    }, null)
})(request, args)

