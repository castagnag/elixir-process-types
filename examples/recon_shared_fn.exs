# Reconstruction (Section 9.3 of the paper): dependencies through an unannotated fn
# (GRAMMAR.md, §11, Dependencies). The main process and the process spawned at line 18
# both run the receive of relay. For the main process the send to parent is a send to
# itself, left out of its demands; for the spawned process it forwards the payload to the
# main process, whose interface it therefore depends on: it accepts {:fwd, x} only for
# the x that the main process accepts. The type of relay, (-> t)@[o, i] with t the type
# of x, mentions the type of a capture variable, but the calls of relay do not make the
# main process depend on the spawned one; read literally, Definition def:recon-depends
# would make each depend on the other, and neither interface would be reconstructed.
# Expected: accepted.
# mode: reconstruct
# interface (line 18): {:fwd, integer()}
# interface (main): integer()

parent = self()
relay = fn -> receive do {:fwd, x} -> send(parent, x) end end

spawn(fn -> relay.() end)
relay.()

receive do
  n -> n + 1
end
