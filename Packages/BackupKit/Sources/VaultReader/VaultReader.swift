import BackupCore
import Foundation
#if os(Windows)
import WinSDK
#endif

@main
enum VaultReader {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] { print(ReaderCommand.usage); return }
        do {
            print(try ReaderCommand.run(args, password: readPassword()))
        } catch is CancellationError {
            exit(130)
        } catch ReaderCommand.Failure.usage {
            fail(ReaderCommand.usage)
        } catch ReaderCommand.Failure.unsafeDestination {
            fail("Choose a new folder inside an existing private directory without links.")
        } catch ReaderCommand.Failure.damagedHistory {
            fail("Damaged version history. Use list and export an intact version by UUID.")
        } catch ReaderCommand.Failure.terminal {
            fail("Unable to read the password privately.")
        } catch {
            #if os(macOS) || os(Linux)
            if let failure = error as? VaultDelta.Failure { fail(failure.localizedDescription) }
            #endif
            if let failure = error as? BackupError { fail(failure.localizedDescription) }
            fail("Operation failed. Check the vault and output folder.")
        }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }

    private static func readPassword() throws -> String {
        #if os(Windows)
        let handle = GetStdHandle(DWORD(bitPattern: -10))
        var mode: DWORD = 0
        let interactive = GetConsoleMode(handle, &mode)
        if interactive && !SetConsoleMode(handle, mode & ~DWORD(ENABLE_ECHO_INPUT)) {
            throw ReaderCommand.Failure.terminal
        }
        defer { if interactive { _ = SetConsoleMode(handle, mode) } }
        #else
        let interactive = isatty(STDIN_FILENO) != 0
        var previous = termios()
        if interactive {
            guard tcgetattr(STDIN_FILENO, &previous) == 0 else { throw ReaderCommand.Failure.terminal }
            var hidden = previous
            // Read interrupt keystrokes as cancellation so the original terminal mode is restored.
            hidden.c_lflag &= ~tcflag_t(ECHO | ECHONL | ISIG | ICANON)
            guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden) == 0 else { throw ReaderCommand.Failure.terminal }
        }
        defer { if interactive { _ = tcsetattr(STDIN_FILENO, TCSAFLUSH, &previous) } }
        #endif
        if interactive { FileHandle.standardError.write(Data("Vault password: ".utf8)) }
        defer { if interactive { FileHandle.standardError.write(Data("\n".utf8)) } }
        #if !os(Windows)
        if interactive {
            var bytes: [UInt8] = []
            var byte: UInt8 = 0
            while read(STDIN_FILENO, &byte, 1) == 1 {
                switch byte {
                case 10, 13:
                    guard let password = String(bytes: bytes, encoding: .utf8) else { throw BackupError.password }
                    return password
                case 3, 4, 26, 28: throw CancellationError()
                case 8, 127:
                    while let last = bytes.popLast(), last & 0xc0 == 0x80 { }
                case 21: bytes.removeAll()
                default:
                    guard bytes.count < BackupVault.passwordBytes.upperBound else { throw BackupError.password }
                    bytes.append(byte)
                }
            }
            throw ReaderCommand.Failure.terminal
        }
        #endif
        guard let line = readLine() else { throw ReaderCommand.Failure.terminal }
        return line
    }
}
