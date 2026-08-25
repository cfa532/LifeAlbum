((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const SERVER_VERSION = "0.4.0"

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
        service: "LifeDriveServerApp",
        server_version: SERVER_VERSION,
        status: "ok",
        development_stage: "file-storage-api",
        storage_authority: "file-type-mimei",
        runtime: "leither-javascript-mapp",
        module_loading: false,
        mutation_commit: "FilesFlush+MFSetCid",
        database_mimei_allowed: false,
        security_mode: "compatibility-private-development/v1",
        protected_operations: "private-node compatibility grant"
    }, null)
})(request, args)
