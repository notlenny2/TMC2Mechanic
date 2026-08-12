# TMC2 Mechanic, Kickoff Team Meeting (2026-08-10)

Attendees: The Director, The Designer, The Optimizer, The Engineer, The Salesman, The Marketer, The Futurist

Project as pitched by TJ: A portable, flash-drive-deployable Windows diagnostic tool with a GUI. The tech tells the bot what the customer is reporting, the bot reads system logs and configuration, and produces a diagnosis. Diagnose only, no fixes. Covers network connectivity, printer connection status, Microsoft installation issues, Windows Update issues, power management issues, and similar. The tool may only touch system files and logs, never sensitive customer data.

---

**The Director:** Before anyone falls in love with an idea, remember who uses this: a tech standing at a customer's desk with the customer hovering. Speed to answer and trust in the answer are everything. My concern list going in: how the tech describes the problem, how the tool decides what to check, what the output looks like, and how we prove it never touched customer data. That last one is a sales asset, not just a safety rule. Floor's open.

**The Engineer:** The diagnostics have to actually be right. Anyone can dump event logs on the screen, that's not a diagnosis, that's homework. Each check needs to end in a verdict: here is what's broken, here is the evidence, here is what I'd look at next. I want to know how deep TJ wants each of the five areas to go, because "network issues" spans from "cable unplugged" to "DNS poisoned by a bad VPN client". Also, admin rights. Half the good logs need elevation. We need to know if techs will always have admin creds at these sites.

**The Designer:** The magic moment is the tech typing "customer says the printer disappears every morning" and the tool lighting up the right checks by itself. That conversation is the product. If it's just five checkboxes, it's Device Manager with makeup on. I want to know how conversational TJ imagines this. Does the bot ask follow-up questions? Does it explain findings in plain English so the tech can read it aloud to the customer? The report the customer sees, or doesn't see, is a design decision too.

**The Optimizer:** Careful. This runs from a flash drive on unknown, possibly broken machines. That means: no installs, no dependencies, no internet assumptions, fast startup, and it can't lean on anything fancy that an old Windows 10 box won't have. Every check must be time-boxed so a dead network doesn't hang the whole scan for five minutes. I also want a hard cap on scope creep. Five diagnostic areas, done excellently, beats fifteen done poorly. And I want to know which Windows versions we actually have to support, because that decides everything about how lean we can be.

**The Engineer:** Agreed on time-boxing, disagreed on scope. If a check is cheap and read-only, add it. Disk health, for example, explains half of "slow computer" tickets.

**The Optimizer:** That's exactly the creep I mean. TJ listed five areas. Sixth area is a version 2 conversation.

**The Salesman:** Is this internal tooling or a product? Big fork in the road. If it's internal for TMC2 techs, the value is billable-hour efficiency and looking sharp in front of clients. If it's a product, MSP tooling is a real market, other shops would pay for this. Even internal, there's a play: the report becomes a leave-behind with TMC2 branding on it. "Here's the health report we ran." That's marketing collateral generated automatically at every service call.

**The Marketer:** Building on that, the branded report is the viral loop. Customer shows it to another business owner, that's a referral engine. But I need to know whether this tool is allowed to be seen by customers at all, or if it's strictly behind-the-curtain. Also, the name. TMC2 Mechanic is solid and on-brand. Does the bot itself get a personality, a name the techs will actually talk about?

**The Futurist:** Three things nobody's said. One: fleet memory. Every scan saved is data. Fifty scans later, the tool can say "this is the fourth machine at this client with the same DNS failure", that's a pattern no single tech would spot. Two: the offline brain today should be built so a real AI brain can slot in later without rebuilding, the symptom-to-check mapping is exactly what a model is good at. Three: diagnose-only is today, but the obvious sequel is "generate the fix script but don't run it", the tech reviews and runs it themselves. Design the findings so each one could carry a suggested remedy later.

**The Optimizer:** All three are v2. But I'll concede the Futurist one point: structure the findings data properly from day one so those doors stay open. Costs nothing now.

**The Director:** Synthesis. There's real agreement here: the symptom-to-checks conversation is the heart, verdicts not log dumps, time-boxed read-only checks, provable no-customer-data guarantee, and findings structured so AI, fleet memory, and suggested fixes can bolt on later without a rewrite. The open questions are TJ's to answer, and they cluster into: who uses it and where, how the bot conversation should feel, how deep each of the five areas goes, what the output and report look like, the security and trust story, deployment realities, and where this sits in the business. We drafted forty questions. TJ answers, we reconvene on the spec.

Meeting adjourned pending TJ's answers.

---

## The 40 Questions

(Delivered to TJ in chat, recorded here verbatim.)

### Who's using it, and where
1. Is this for your TMC2 techs only, or could you see selling or giving it to other MSPs someday?
2. How many techs would realistically use it day to day?
3. Are they mostly seasoned techs, newer ones, or a mix? (Decides how much hand-holding the wording needs.)
4. Will techs always have admin passwords at these customer sites, or do they sometimes work without them?
5. Are these mostly business machines joined to a company network, home-style setups, or both?
6. What Windows versions do you still see out there? Any Windows 10 machines, or older, still on your books?
7. Roughly how long should a full scan be allowed to take before a tech gets annoyed? One minute? Five?

### The bot conversation
8. When the tech types what's wrong, should the bot ask follow-up questions ("is it one printer or all of them?"), or just pick checks and go?
9. Should the bot have a name and personality, or stay a plain professional tool?
10. Should techs also be able to skip typing and just tick the areas they want checked?
11. If the tech's description doesn't match anything, what should happen? Run everything? Ask them to rephrase?
12. Should there be a "just check everything" button for a full workup?

### The five areas, how deep
13. Network: is "internet is down or slow" the main complaint, or do you also hit VPN, file-share, and domain problems you'd want covered?
14. Printers: mostly network printers at these sites, USB printers, or both?
15. Printers: do you want it to reach out and ping the printer itself to see if it's alive on the network?
16. Install issues: is this mostly Office and Microsoft apps failing to install, or any software in general?
17. Windows Update: do any of your clients use a company update server (WSUS or Intune style), or is it all plain Windows Update?
18. Power: is the usual complaint "it won't sleep or wake", "it randomly shuts off", or both?
19. Power: do laptops matter here (battery checks), or is this mostly desktops?
20. Are there other complaint types you hear weekly that you wish were on the list? (Slow computer, disk full, blue screens?)
21. If yes to 20, should any of those make it into version 1, or strictly the five areas first?

### Output and reports
22. When the scan finishes, what does the tech need first: a one-line verdict, a ranked list of problems, or the full detail?
23. Should every finding come with a "what I'd check next" suggestion for the tech, even though the tool doesn't fix anything?
24. Do you want a saved report file for every scan, or only when the tech asks for one?
25. Would you ever hand the report (or a cleaned-up version) to the customer, maybe with TMC2 branding on it?
26. Should reports pile up on the flash drive so you build a history, or get wiped regularly?
27. Do you want the customer's business name or ticket number typed in at the start so reports are traceable, or keep reports anonymous by design?

### Security and trust
28. Should the tool show some kind of visible proof of what it read, like a "here's everywhere I looked" list, so you can show customers it never opened their files?
29. Some Windows logs can mention things like document names in a print queue or usernames in event logs. Is "truncate and minimize" good enough, or do you want an aggressive scrub of anything name-like before it hits a report?
30. Should the tool refuse to run checks it considers out of bounds even if a tech tries, or trust your techs fully?
31. Any client contracts or compliance rules (HIPAA-type clients, for example) this tool needs to respect from day one?

### Deployment and the flash drive
32. One shared flash drive per tech, or several drives floating around the shop?
33. Some customer sites block USB drives entirely. Do you also want it runnable from a network share or a download link as a backup?
34. When you improve the tool, how should updates get onto the drives, techs re-copy it themselves, or something smarter?
35. Should the tool work completely with zero internet, even for the checks? (A network check has to try reaching the internet, but everything else can stay local.)

### Look, feel, and business
36. Look-wise: clean and corporate to match TMC2, or is this a place for some personality?
37. Light mode, dark mode, or techs choose?
38. Is there any world where this becomes a paid product for other MSPs, or is that a hard no?
39. Should the report be a quiet TMC2 ad (logo, "prepared by", contact info), or unbranded?

### The future
40. Down the road: the obvious sequel is the bot suggesting the fix (without running it), plus spotting patterns across all your clients' machines ("fourth computer this month with the same update failure"). Does that future excite you, and should I build today's version with those doors left open?
