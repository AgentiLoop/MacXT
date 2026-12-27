import MB8795Ethernet
import UserModeNetwork

// Core connects the independent network service to the machine's Ethernet interface.
extension UserNetwork: @retroactive NetworkAttachment {}