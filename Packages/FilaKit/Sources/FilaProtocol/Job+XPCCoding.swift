#if canImport(XPC)
    import Foundation
    import XPC

    // MARK: - JobRequest

    public extension JobRequest {
        func encode(into request: xpc_object_t) {
            xpc_dictionary_set_uint64(request, FilaWireKey.jobKind, kind.rawValue)
            let array = xpc_array_create(nil, 0)
            for source in sources {
                xpc_array_set_string(array, FilaXPC.arrayAppend, source)
            }
            xpc_dictionary_set_value(request, FilaWireKey.sources, array)
            if let destination {
                xpc_dictionary_set_string(request, FilaWireKey.destination, destination)
            }
            if let taskID { xpc_dictionary_set_string(request, FilaWireKey.taskID, taskID.uuidString) }
            if let removal {
                let data = (try? JSONEncoder().encode(removal)) ?? Data()
                data.withUnsafeBytes {
                    xpc_dictionary_set_data(request, FilaWireKey.removal, $0.baseAddress, $0.count)
                }
            }
            if let notification {
                let notice = xpc_dictionary_create(nil, nil, 0)
                xpc_dictionary_set_string(notice, "id", notification.operationID.uuidString)
                xpc_dictionary_set_string(notice, "subject", notification.subject)
                xpc_dictionary_set_string(notice, "completed", notification.completedTitle)
                xpc_dictionary_set_string(notice, "failed", notification.failedTitle)
                xpc_dictionary_set_string(notice, "skipped", notification.skippedTitle)
                xpc_dictionary_set_bool(notice, "delivery", notification.isDelivery)
                xpc_dictionary_set_value(request, FilaWireKey.notification, notice)
            }
            xpc_dictionary_set_bool(request, FilaWireKey.useTrash, useTrash)
            if let trashID {
                xpc_dictionary_set_string(request, FilaWireKey.trashID, trashID.uuidString)
            }
            xpc_dictionary_set_bool(request, FilaWireKey.overwrite, overwrite)
            if keepBoth { xpc_dictionary_set_bool(request, FilaWireKey.keepBoth, true) }
            if let folderConflict { xpc_dictionary_set_uint64(request, FilaWireKey.folderConflict, folderConflict.rawValue) }
            xpc_dictionary_set_bool(request, FilaWireKey.overrideGuard, overrideGuard)
            query?.encode(into: request)
            archive?.encode(into: request)
        }

        init?(decoding request: xpc_object_t) {
            guard let kind = FilaJobKind(rawValue: xpc_dictionary_get_uint64(request, FilaWireKey.jobKind))
            else { return nil }
            guard let array = xpc_dictionary_get_array(request, FilaWireKey.sources) else { return nil }
            var sources: [String] = []
            for index in 0 ..< xpc_array_get_count(array) {
                guard let value = xpc_array_get_string(array, index) else { return nil }
                sources.append(String(cString: value))
            }
            guard !sources.isEmpty else { return nil }
            let folderConflictCode = xpc_dictionary_get_uint64(request, FilaWireKey.folderConflict)
            let folderConflict = FolderConflict(rawValue: folderConflictCode)
            guard folderConflictCode == 0 || folderConflict != nil else { return nil }
            var taskID: UUID?
            if xpc_dictionary_get_value(request, FilaWireKey.taskID) != nil {
                guard kind.persistsAcrossDisconnect,
                      let raw = xpc_dictionary_get_string(request, FilaWireKey.taskID),
                      let id = UUID(uuidString: String(cString: raw)) else { return nil }
                taskID = id
            }
            var trashID: UUID?
            if let text = xpc_dictionary_get_string(request, FilaWireKey.trashID) {
                guard let identity = UUID(uuidString: String(cString: text)) else { return nil }
                trashID = identity
            }
            self.init(
                kind: kind,
                sources: sources,
                destination: xpc_dictionary_get_string(request, FilaWireKey.destination).map { String(cString: $0) },
                taskID: taskID,
                useTrash: xpc_dictionary_get_bool(request, FilaWireKey.useTrash),
                trashID: trashID,
                overwrite: xpc_dictionary_get_bool(request, FilaWireKey.overwrite),
                keepBoth: xpc_dictionary_get_bool(request, FilaWireKey.keepBoth),
                folderConflict: folderConflict,
                overrideGuard: xpc_dictionary_get_bool(request, FilaWireKey.overrideGuard),
                query: SearchQuery(decoding: request),
                archive: ArchiveOptions(decoding: request),
            )
            if xpc_dictionary_get_value(request, FilaWireKey.removal) != nil {
                var length = 0
                guard let bytes = xpc_dictionary_get_data(request, FilaWireKey.removal, &length), length > 0,
                      let snapshot = try? JSONDecoder().decode(RemovalSnapshot.self, from: Data(bytes: bytes, count: length)),
                      snapshot.validates(self) else { return nil }
                removal = snapshot
            }
            if let notice = xpc_dictionary_get_value(request, FilaWireKey.notification) {
                guard taskID != nil, xpc_get_type(notice) == FilaXPC.typeDictionary,
                      let id = xpc_dictionary_get_string(notice, "id"), let operationID = UUID(uuidString: String(cString: id)),
                      let subject = xpc_dictionary_get_string(notice, "subject"),
                      let completed = xpc_dictionary_get_string(notice, "completed"),
                      let failed = xpc_dictionary_get_string(notice, "failed"),
                      let skipped = xpc_dictionary_get_string(notice, "skipped"),
                      let delivery = xpc_dictionary_get_value(notice, "delivery"), xpc_get_type(delivery) == FilaXPC.typeBool,
                      [subject, completed, failed, skipped].allSatisfy({ (1 ... 512).contains(strnlen($0, 513)) })
                else { return nil }
                notification = JobNotification(
                    operationID: operationID, subject: String(cString: subject), completedTitle: String(cString: completed),
                    failedTitle: String(cString: failed), skippedTitle: String(cString: skipped), isDelivery: xpc_bool_get_value(delivery),
                )
            }
        }
    }

    // MARK: - JobEvent

    public extension JobEvent {
        /// Job events travel as their own message on the peer connection, so the
        /// operation code and the job id go in beside the payload.
        func encoded(jobIdentifier: UInt64) -> xpc_object_t {
            let message = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_uint64(message, FilaWireKey.operation, FilaOperation.jobEvent.rawValue)
            xpc_dictionary_set_uint64(message, FilaWireKey.jobIdentifier, jobIdentifier)
            switch self {
            case let .progress(progress):
                xpc_dictionary_set_bool(message, FilaWireKey.jobPhase, false)
                xpc_dictionary_set_int64(message, FilaWireKey.bytesDone, progress.bytesDone)
                xpc_dictionary_set_int64(message, FilaWireKey.bytesTotal, progress.bytesTotal)
                xpc_dictionary_set_int64(message, FilaWireKey.itemsDone, progress.itemsDone)
                xpc_dictionary_set_int64(message, FilaWireKey.itemsTotal, progress.itemsTotal)
                xpc_dictionary_set_string(message, FilaWireKey.path, progress.currentPath)
                xpc_dictionary_set_bool(message, FilaWireKey.committing, progress.isCommitting)
            case let .completed(failure, skipped):
                xpc_dictionary_set_bool(message, FilaWireKey.jobPhase, true)
                failure.encode(into: message)
                xpc_dictionary_set_int64(message, FilaWireKey.skippedItems, skipped)
            }
            return message
        }

        /// Returns nil when the message is not a job event.
        static func decode(_ message: xpc_object_t) -> (jobIdentifier: UInt64, event: JobEvent)? {
            guard xpc_get_type(message) == FilaXPC.typeDictionary else { return nil }
            guard xpc_dictionary_get_uint64(message, FilaWireKey.operation) == FilaOperation.jobEvent.rawValue
            else { return nil }
            let identifier = xpc_dictionary_get_uint64(message, FilaWireKey.jobIdentifier)
            let path = xpc_dictionary_get_string(message, FilaWireKey.path).map { String(cString: $0) }
            if xpc_dictionary_get_bool(message, FilaWireKey.jobPhase) {
                return (identifier, .completed(
                    FilaFailure.decodeOutcome(message),
                    skipped: max(0, xpc_dictionary_get_int64(message, FilaWireKey.skippedItems)),
                ))
            }
            return (identifier, .progress(JobProgress(
                bytesDone: xpc_dictionary_get_int64(message, FilaWireKey.bytesDone),
                bytesTotal: xpc_dictionary_get_int64(message, FilaWireKey.bytesTotal),
                itemsDone: xpc_dictionary_get_int64(message, FilaWireKey.itemsDone),
                itemsTotal: xpc_dictionary_get_int64(message, FilaWireKey.itemsTotal),
                currentPath: path ?? "",
                isCommitting: xpc_dictionary_get_bool(message, FilaWireKey.committing),
            )))
        }
    }

    public extension JobSnapshot {
        func encoded() -> xpc_object_t {
            let message: xpc_object_t
            switch status {
            case .running(nil):
                message = xpc_dictionary_create(nil, nil, 0)
                xpc_dictionary_set_uint64(message, FilaWireKey.jobIdentifier, identifier)
                xpc_dictionary_set_bool(message, FilaWireKey.jobPhase, false)
            case let .running(progress?):
                message = JobEvent.progress(progress).encoded(jobIdentifier: identifier)
            case let .completed(outcome, skipped):
                message = JobEvent.completed(outcome, skipped: skipped).encoded(jobIdentifier: identifier)
            }
            JobRequest(kind: kind, sources: sources, destination: destination, taskID: taskID).encode(into: message)
            return message
        }

        init?(decoding message: xpc_object_t) {
            guard xpc_get_type(message) == FilaXPC.typeDictionary,
                  let request = JobRequest(decoding: message), let taskID = request.taskID,
                  let phase = xpc_dictionary_get_value(message, FilaWireKey.jobPhase),
                  xpc_get_type(phase) == FilaXPC.typeBool else { return nil }
            let identifier = xpc_dictionary_get_uint64(message, FilaWireKey.jobIdentifier)
            guard identifier != 0 else { return nil }
            let status: JobStatus
            if xpc_bool_get_value(phase) {
                guard let code = xpc_dictionary_get_value(message, FilaWireKey.code),
                      xpc_get_type(code) == FilaXPC.typeInt64, FilaReplyCode(rawValue: xpc_int64_get_value(code)) != nil,
                      case let .completed(outcome, skipped)? = JobEvent.decode(message)?.event else { return nil }
                status = .completed(outcome, skipped: skipped)
            } else if xpc_dictionary_get_value(message, FilaWireKey.bytesDone) != nil {
                guard case let .progress(progress)? = JobEvent.decode(message)?.event else { return nil }
                status = .running(progress)
            } else {
                status = .running(nil)
            }
            self.init(identifier: identifier, taskID: taskID, kind: request.kind, sources: request.sources, destination: request.destination, status: status)
        }
    }
#endif
