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

    function hasApi(name) {
        return typeof lapi !== "undefined" && lapi !== null && typeof lapi[name] === "function"
    }

    function inspect(names) {
        const result = {}
        for (let index = 0; index < names.length; index += 1) {
            result[names[index]] = hasApi(names[index])
        }
        return result
    }

    function missingOf(capabilities) {
        const missing = []
        const names = Object.keys(capabilities)
        for (let index = 0; index < names.length; index += 1) {
            if (!capabilities[names[index]]) {
                missing.push(names[index])
            }
        }
        return missing
    }

    function everyAvailable(capabilities) {
        return missingOf(capabilities).length === 0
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

    try {
        const runtime = inspect([
            "BELoginAsAuthor",
            "GetVar",
            "RunMApp",
            "Debug",
            "Error"
        ])
        const mimei = inspect([
            "MMCreate",
            "MMOpen",
            "MMOpenUrl",
            "MMClose",
            "MMBackup",
            "MMRelease",
            "MMRestore",
            "MMDelVers"
        ])
        const file = inspect([
            "MFOpenByPath",
            "MFClose",
            "MFOpenTempFile",
            "MFTemp2MacFile",
            "MFTemp2Files",
            "MFTemp2Ipfs",
            "MFSetCid",
            "MFSetObject",
            "MFGetObject",
            "MFSetData",
            "MFGetData",
            "MFGetSize",
            "MFStat",
            "MFIsExist",
            "MFReaddir",
            "MFTruncate"
        ])
        const currentFileTree = inspect([
            "FilesCopy",
            "FilesLs",
            "FilesMkdir",
            "FilesRm",
            "FilesMv",
            "FilesFlush",
            "FilesStat"
        ])
        const legacyFileTree = inspect([
            "FSFind",
            "FSMkDir",
            "FSRemoveAll",
            "FSStat",
            "FSCopy",
            "FSRename"
        ])
        const distribution = inspect([
            "MiMeiPublish",
            "MiMeiProvide",
            "MiMeiFindProvs",
            "MiMeiSync",
            "MiMeiIsProvider",
            "MiMeiUnprovide",
            "MiMeiUnpublish"
        ])
        const distributionCore = {
            MiMeiPublish: distribution.MiMeiPublish,
            MiMeiProvide: distribution.MiMeiProvide,
            MiMeiFindProvs: distribution.MiMeiFindProvs,
            MiMeiSync: distribution.MiMeiSync
        }

        const fileReadReady = mimei.MMOpenUrl && file.MFGetData && file.MFGetSize
        const temporaryWriteReady = runtime.BELoginAsAuthor && mimei.MMCreate && file.MFOpenTempFile && file.MFTemp2Files && file.MFSetCid && file.MFSetData && file.MFGetSize && currentFileTree.FilesMkdir && currentFileTree.FilesFlush
        const directoryMutationReady = everyAvailable(currentFileTree) || everyAvailable(legacyFileTree)

        return response(true, requestId, {
            service: "LifeDriveServerApp",
            storage_type: "file",
            storage_model: "direct-filesystem/v1",
            drive_mark: "lifeDrive",
            mimei_data_type_value: 1,
            runtime_contract: {
                language: "javascript",
                module_loading: false,
                self_contained_entries: true,
                explicit_self_invocation: true
            },
            mutation_contract: {
                work_root: "/appDrive",
                commit: "FilesFlush+MFSetCid",
                mix_mmbackup_with_setcid: false
            },
            synchronization_contract: {
                exposed_by_lifedrive: false,
                resolve_owner_before_sync: true,
                skip_when_local_owner: true
            },
            groups: {
                runtime: runtime,
                mimei: mimei,
                file: file,
                current_file_tree: currentFileTree,
                legacy_file_tree: legacyFileTree,
                distribution: distribution
            },
            readiness: {
                file_read: fileReadReady,
                temporary_write: temporaryWriteReady,
                directory_mutation: directoryMutationReady,
                commit: file.MFSetCid,
                distribution: everyAvailable(distributionCore),
                private_development_operations: true,
                production_authorization: false
            },
            missing: {
                runtime: missingOf(runtime),
                mimei: missingOf(mimei),
                file: missingOf(file),
                current_file_tree: missingOf(currentFileTree),
                legacy_file_tree: missingOf(legacyFileTree),
                distribution: missingOf(distribution)
            }
        }, null)
    } catch (error) {
        if (typeof lapi !== "undefined" && lapi && typeof lapi.Error === "function") {
            lapi.Error("LifeDrive server_capabilities failed: request_id=%s error=%s", requestId, String(error && error.message ? error.message : error))
        }
        return response(false, requestId, null, {
            code: "lifedrive.server.capability_probe_failed",
            message_key: "error.server.capability_probe_failed",
            retryable: false
        })
    }
})(request, args)
