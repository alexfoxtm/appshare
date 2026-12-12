The protocol code and LAN discovery logic derive from the Apache-2.0 Sill
sources at AppShare revision 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02.
See LICENSE and NOTICE here and the Network Android README for the original
port notes. LAN owns Crypto (including the shared hex decoder), Identity,
Json, Wire, the compare calculation from Pairing and the constants from Tls.
The discovery adapter now consumes revocable native owners.
