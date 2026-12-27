// The Ethernet controller's attachment conformance is owned by the composition layer.
import LANBridge
import MB8795Ethernet

extension BPFLink: @retroactive NetworkAttachment {}
