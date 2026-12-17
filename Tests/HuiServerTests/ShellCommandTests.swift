import HuiCore
import Testing

@testable import HuiDaemon
@testable import HuiServer

private let res = "/res"
private let exists: @Sendable (String) -> Bool = { $0.hasPrefix("/res/shell-integration") }

@Test func loginShellGetsDashArgv0() {
    let c = ShellCommand.make(
        command: nil, integration: .none, env: [:], loginShell: "/bin/zsh", home: "/home/u", fileExists: exists)
    #expect(c.path == "/bin/zsh")
    #expect(c.argv == ["-zsh"])
}

@Test func zshIntegrationSwapsZdotdir() {
    let c = ShellCommand.make(
        command: nil, integration: .detect, env: ["GHOSTTY_RESOURCES_DIR": res, "ZDOTDIR": "/home/u/.zsh"],
        loginShell: "/bin/zsh", home: "/home/u", fileExists: exists)
    #expect(c.env["ZDOTDIR"] == "/res/shell-integration/zsh")
    #expect(c.env["GHOSTTY_ZSH_ZDOTDIR"] == "/home/u/.zsh")
}

@Test func bashIntegrationInjectsPosixAndEnv() {
    let c = ShellCommand.make(
        command: ["/opt/homebrew/bin/bash", "--noprofile", "--norc"], integration: .detect,
        env: ["GHOSTTY_RESOURCES_DIR": res], loginShell: "/bin/zsh", home: "/home/u", fileExists: exists)
    #expect(c.path == "/opt/homebrew/bin/bash")
    #expect(c.argv == ["/opt/homebrew/bin/bash", "--posix"])
    #expect(c.env["ENV"] == "/res/shell-integration/bash/ghostty.bash")
    #expect(
        c.env["GHOSTTY_BASH_INJECT"] == "1 --noprofile --norc" || c.env["GHOSTTY_BASH_INJECT"] == "1 --norc --noprofile"
    )
    #expect(c.env["HISTFILE"] == "/home/u/.bash_history")
    #expect(c.env["GHOSTTY_BASH_UNEXPORT_HISTFILE"] == "1")
}

#if os(macOS)
@Test func appleBashSkipsIntegration() {
    let argv = ["/bin/bash", "--noprofile", "--norc"]
    let c = ShellCommand.make(
        command: argv, integration: .detect, env: ["GHOSTTY_RESOURCES_DIR": res],
        loginShell: "/bin/zsh", home: "/home/u", fileExists: exists)
    #expect(c.argv == argv)
    #expect(c.env["ENV"] == nil)
}
#endif

@Test func bashWithPosixOrCommandSkipsIntegration() {
    for argv in [["/bin/bash", "--posix"], ["/bin/bash", "-c", "ls"], ["/bin/bash", "-ic", "ls"]] {
        let c = ShellCommand.make(
            command: argv, integration: .detect, env: ["GHOSTTY_RESOURCES_DIR": res],
            loginShell: "/bin/zsh", home: "/home/u", fileExists: exists)
        #expect(c.argv == argv)
        #expect(c.env["ENV"] == nil)
    }
}

@Test func fishPrependsXdgDataDirs() {
    let c = ShellCommand.make(
        command: ["/opt/fish"], integration: .fish, env: ["GHOSTTY_RESOURCES_DIR": res, "XDG_DATA_DIRS": "/a:/b"],
        loginShell: "/bin/zsh", home: "/home/u", fileExists: exists)
    #expect(c.env["XDG_DATA_DIRS"] == "/res/shell-integration:/a:/b")
    #expect(c.env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] == "/res/shell-integration")
}

@Test func xdgDefaultsWhenUnset() {
    let c = ShellCommand.make(
        command: ["/opt/elvish"], integration: .detect, env: ["GHOSTTY_RESOURCES_DIR": res],
        loginShell: "/bin/zsh", home: "/h", fileExists: exists)
    #expect(c.env["XDG_DATA_DIRS"] == "/res/shell-integration:/usr/local/share:/usr/share")
}

@Test func integrationIsSkippedWithoutResourcesOrWhenNone() {
    let a = ShellCommand.make(
        command: nil, integration: .zsh, env: [:], loginShell: "/bin/zsh", home: "/h", fileExists: exists)
    #expect(a.env["ZDOTDIR"] == nil)
    let b = ShellCommand.make(
        command: ["/bin/bash"], integration: .none, env: ["GHOSTTY_RESOURCES_DIR": res], loginShell: "/bin/zsh",
        home: "/h", fileExists: exists)
    #expect(b.argv == ["/bin/bash"])
    #expect(b.env["ENV"] == nil)
}

@Test func missingResourceFilesLeaveEnvUntouched() {
    let none: (String) -> Bool = { _ in false }
    let env = ["GHOSTTY_RESOURCES_DIR": res, "ENV": "/e"]
    let c = ShellCommand.make(
        command: ["/bin/bash"], integration: .bash, env: env, loginShell: "/bin/zsh", home: "/h", fileExists: none)
    #expect(c.env == env)
    #expect(c.argv == ["/bin/bash"])
}

@Test func bashKeepsExistingEnvHistfileRcfileAndSeparator() {
    let c = ShellCommand.make(
        command: ["bash", "--rcfile", "r.sh", "-i", "--", "--x"], integration: .bash,
        env: ["GHOSTTY_RESOURCES_DIR": res, "ENV": "/e", "HISTFILE": "/h/hist"],
        loginShell: "/bin/zsh", home: "/home/u", fileExists: exists)
    #expect(c.argv == ["bash", "--posix", "-i", "--", "--x"])
    #expect(c.env["GHOSTTY_BASH_ENV"] == "/e")
    #expect(c.env["GHOSTTY_BASH_RCFILE"] == "r.sh")
    #expect(c.env["HISTFILE"] == "/h/hist")
    #expect(c.env["GHOSTTY_BASH_UNEXPORT_HISTFILE"] == nil)
    #expect(c.env["GHOSTTY_BASH_INJECT"] == "1")
}

@Test func defaultLoginShellPrefersShellEnv() {
    #expect(ShellCommand.defaultLoginShell(environment: ["SHELL": "/bin/fish"]) == "/bin/fish")
    #expect(!ShellCommand.defaultLoginShell(environment: [:]).isEmpty)
}
