import Foundation
import Carbon
// Sends a claude:// link (Apple Event GURL) to ONE process by pid. Usage: sendurl <pid> <url>
// Build: swiftc -o sendurl sendurl.swift
let pid = pid_t(CommandLine.arguments[1])!
let url = CommandLine.arguments[2]
let target = NSAppleEventDescriptor(processIdentifier: pid)
let ev = NSAppleEventDescriptor(eventClass: AEEventClass(0x4755524C), eventID: AEEventID(0x4755524C),
                                targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
ev.setParam(NSAppleEventDescriptor(string: url), forKeyword: AEKeyword(keyDirectObject))
do { _ = try ev.sendEvent(options: NSAppleEventDescriptor.SendOptions.noReply, timeout: 10); print("sent") } catch { print("error: \(error)") }
