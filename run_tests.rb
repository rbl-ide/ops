// Root test runner for the verified vscode-client component.
// Run with: rb run run_tests.rb

import VscodeClient

test "lifecycle: stopped -> starting -> running -> stopping -> stopped"
    set server to VscodeClient.new_server()
    expect server.state to be "stopped"
    set starting to VscodeClient.handle_lifecycle(server, "startRequested")
    expect starting.state to be "starting"
    set running to VscodeClient.handle_lifecycle(starting, "serverReady")
    expect running.state to be "running"
    expect running.generation to be 1
    set stopping to VscodeClient.handle_lifecycle(running, "stopRequested")
    expect stopping.state to be "stopping"
    set stopped to VscodeClient.handle_lifecycle(stopping, "serverExited")
    expect stopped.state to be "stopped"
    expect stopped.exits to be 1
end

test "lifecycle: illegal and duplicate events preserve state and counters"
    set server to VscodeClient.new_server()
    expect VscodeClient.handle_lifecycle(server, "serverReady").state to be "stopped"
    expect VscodeClient.handle_lifecycle(server, "stopRequested").state to be "stopped"
    expect VscodeClient.handle_lifecycle(server, "serverExited").exits to be 0
    expect VscodeClient.handle_lifecycle(server, "unknown").state to be "stopped"
    set running to VscodeClient.restart_server(server)
    set again to VscodeClient.handle_lifecycle(running, "startRequested")
    expect again.state to be "running"
    expect again.generation to be 1
    set stopping to VscodeClient.handle_lifecycle(running, "stopRequested")
    set still to VscodeClient.handle_lifecycle(stopping, "stopRequested")
    expect still.state to be "stopping"
    expect still.generation to be 1
end

test "lifecycle: shutdown and restart converge from every state"
    set stopped to VscodeClient.new_server()
    set starting to VscodeClient.handle_lifecycle(stopped, "startRequested")
    set running to VscodeClient.handle_lifecycle(starting, "serverReady")
    set stopping to VscodeClient.handle_lifecycle(running, "stopRequested")
    for each server in [stopped, starting, running, stopping]
        expect VscodeClient.shutdown_server(server).state to be "stopped"
        set restarted to VscodeClient.restart_server(server)
        expect restarted.state to be "running"
        expect VscodeClient.server_is_running(restarted) to be yes
    end
end

test "lifecycle: event processing counts crashes and restarts"
    set crashed to VscodeClient.run_events(VscodeClient.new_server(), ["startRequested", "serverReady", "serverExited"])
    expect crashed.state to be "stopped"
    expect crashed.exits to be 1
    set restarted to VscodeClient.restart_server(crashed)
    expect restarted.state to be "running"
    expect restarted.generation to be 2
    expect restarted.exits to be 1
end

test "format: guards enforce save, setting, language, and server readiness"
    set config to VscodeClient.new_config(yes, 2500, ["redblue", "rbl"])
    set server to VscodeClient.restart_server(VscodeClient.new_server())
    set ok to VscodeClient.format_decision(config, server, {is_save: yes, language: "redblue", document_version: 3})
    expect ok.should_format to be yes
    expect ok.reason to be "format"
    expect ok.timeout_ms to be 2500
    expect ok.document_version to be 3

    set no_save to VscodeClient.format_decision(config, server, {is_save: no, language: "redblue", document_version: 3})
    expect no_save.reason to be "not_save"

    set off to VscodeClient.new_config(no, 1000, ["redblue"])
    set disabled to VscodeClient.format_decision(off, server, {is_save: yes, language: "redblue", document_version: 3})
    expect disabled.reason to be "disabled"

    set bad_lang to VscodeClient.format_decision(config, server, {is_save: yes, language: "plaintext", document_version: 3})
    expect bad_lang.reason to be "unsupported_language"

    set down to VscodeClient.format_decision(config, VscodeClient.new_server(), {is_save: yes, language: "redblue", document_version: 3})
    expect down.reason to be "server_not_running"
    expect VscodeClient.language_supported(config, "rbl") to be yes
    expect VscodeClient.language_supported(config, "plaintext") to be no
end

test "format: handle_save applies fresh edits and discards stale edits"
    set config to VscodeClient.new_config(yes, 1500, ["redblue"])
    set server to VscodeClient.restart_server(VscodeClient.new_server())
    set doc to VscodeClient.new_document("file:///main.rbl", 4, "redblue", "before")
    set fresh to VscodeClient.handle_save(config, server, doc, VscodeClient.new_format_result(4, "after"))
    expect fresh.formatted to be yes
    expect fresh.stale_discarded to be no
    expect fresh.decision.timeout_ms to be 1500
    expect fresh.document.content to be "after"
    expect fresh.document.uri to be doc.uri
    expect fresh.document.version to be 4

    set stale to VscodeClient.handle_save(config, server, doc, VscodeClient.new_format_result(3, "old"))
    expect stale.formatted to be no
    expect stale.stale_discarded to be yes
    expect stale.document.content to be "before"
    expect stale.document.version to be 4
end

test "format: handle_save does nothing when disabled or server is stopped"
    set doc to VscodeClient.new_document("file:///skip.rbl", 1, "redblue", "raw")
    set result to VscodeClient.new_format_result(1, "formatted")
    set off to VscodeClient.new_config(no, 1000, ["redblue"])
    set on to VscodeClient.new_config(yes, 1000, ["redblue"])
    set stopped to VscodeClient.new_server()
    set off_out to VscodeClient.handle_save(off, VscodeClient.restart_server(stopped), doc, result)
    expect off_out.formatted to be no
    expect off_out.decision.reason to be "disabled"
    expect off_out.document.content to be "raw"
    set down_out to VscodeClient.handle_save(on, stopped, doc, result)
    expect down_out.formatted to be no
    expect down_out.decision.reason to be "server_not_running"
    expect down_out.document.content to be "raw"
end
