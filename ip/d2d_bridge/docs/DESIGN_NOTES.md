# d2d_bridge (basic) - Design Notes

## Aim
The smallest link that two chips can use to reach each other's registers without ever hanging a master or using a
damaged word.

## Choices
* **Every access ends.** A lost request or response becomes SLVERR after `TIMEOUT`; a tag stops a late response from
  completing a newer access.
* **Any clock ratio.** Frames are checked in the received clock domain and each message type has its own register
  set, handed over with a toggle. No FIFO can overflow because the protocol allows one of each type in flight.
* **No retry.** Replay needs sequence numbers and buffers; that is what the advanced edition is for.

See the advanced edition's notes for the survey of existing bridges. The RTL was written for this library; no
third-party code was copied. No patent search was made for the basic edition, which uses only long-published
techniques (CRC, timeouts, forwarded clock). That is not legal advice.
