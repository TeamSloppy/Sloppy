import Foundation

#if os(Windows)
import WinSDK

/// Foundation.Process can inherit Core's listening socket and log handles on
/// Windows. Pass only the request pipe and NUL, so a surviving supervisor
/// cannot keep the Core port bound after a crash.
final class SessionSupervisorProcess {
    private let handle: HANDLE

    var isRunning: Bool { WaitForSingleObject(handle, 0) == WAIT_TIMEOUT }

    init(executable: URL, input: Pipe) throws {
        let failed = SessionProcessRegistry.RegistryError.launchFailed
        var read: HANDLE?
        guard DuplicateHandle(GetCurrentProcess(), input.fileHandleForReading._handle, GetCurrentProcess(),
                              &read, 0, true, DWORD(DUPLICATE_SAME_ACCESS)), let read else { throw failed }
        defer { CloseHandle(read) }
        var security = SECURITY_ATTRIBUTES()
        security.nLength = DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size)
        security.bInheritHandle = true
        let output = "NUL".withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                        &security, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let output, output != INVALID_HANDLE_VALUE else { throw failed }
        defer { CloseHandle(output) }

        var bytes: SIZE_T = 0
        _ = InitializeProcThreadAttributeList(nil, 1, 0, &bytes)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: MemoryLayout<UInt>.alignment)
        defer { storage.deallocate() }
        let attributes = OpaquePointer(storage)
        guard InitializeProcThreadAttributeList(attributes, 1, 0, &bytes) else { throw failed }
        defer { DeleteProcThreadAttributeList(attributes) }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.StartupInfo.hStdInput = read
        startup.StartupInfo.hStdOutput = output
        startup.StartupInfo.hStdError = output
        startup.lpAttributeList = attributes
        var information = PROCESS_INFORMATION()
        let argument = SessionProcessSpool.supervisorArgument
        var command = Array("\"\(executable.path)\" \(argument)".utf16) + [0]
        var handles = [read, output]
        let launched = handles.withUnsafeMutableBytes { list -> Bool in
            // PROC_THREAD_ATTRIBUTE_HANDLE_LIST is a function-like SDK macro.
            guard UpdateProcThreadAttribute(attributes, 0, 0x00020002, list.baseAddress,
                                            SIZE_T(list.count), nil, nil) else { return false }
            return executable.path.withCString(encodedAs: UTF16.self) { application in
                withUnsafeMutablePointer(to: &startup) { pointer in
                    pointer.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) {
                        CreateProcessW(application, &command, nil, nil, true,
                                       DWORD(EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW), nil, nil, $0, &information)
                    }
                }
            }
        }
        guard launched, let process = information.hProcess else { throw failed }
        CloseHandle(information.hThread)
        self.handle = process
        try? input.fileHandleForReading.close()
    }

    deinit { CloseHandle(handle) }
}
#else
final class SessionSupervisorProcess {
    private let process = Process()

    var isRunning: Bool { process.isRunning }

    init(executable: URL, input: Pipe) throws {
        process.executableURL = executable
        process.arguments = [SessionProcessSpool.supervisorArgument]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = input
        try process.run()
    }
}
#endif
