/* Practice replies, so the page works with no server: the same events a Halfwild server streams, on a timer. They're the
   app's own practice words. For a real agent, take this file out and give Halfwild.thread your own `answer` (KIT.md). */
(() => {
  const status = (after, text, tool) => [after, "status", { text, tool }];
  const card = (data) => [0.3, "card", data];
  /** Words a few at a time, the way they'd come. */
  const say = (markdown) => (markdown.match(/(\S+\s*){1,3}/g) || []).map((part) => [0.045, "delta", { markdown: part }]);
  const tomorrow = () => {
    const d = new Date(), two = (n) => String(n).padStart(2, "0");
    d.setDate(d.getDate() + 1);
    return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}T09:00`;
  };

  // What it says to each option of its own choice cards.
  const picked = {
    "One group per step": "One group per step, then. I’ll put four lines on the sign-up sheet.",
    "Everyone on every step": "Everyone on every step. It takes a week longer, and they all see the water move.",
    "Let them choose": "Let them choose, then. The sign-up sheet gets two columns: **Build it** and **Plant it**.",
    "The barrel list": "Barrels first. I’ll write up what to buy tonight and put it in the rain garden thread by morning.",
    "The sign-up sheet": "The sign-up sheet first. It’s small; I’ll have a draft in the thread within the hour.",
    "Both, barrels first": "Both, barrels first. The barrel list lands tonight, the sign-up sheet tomorrow.",
    "Friday night": "Friday at 9pm: “early walk tomorrow, shoes by the door.”",
    "Saturday 6:30am": "Saturday at 6:30am: “coffee walk, out the door by 7.”",
    "No reminder": "No reminder, then.",
  };
  // The first of these whose words are in the message answers it.
  const scripts = [
    [/checked:/, () => [status(1, "Writing it down.", "Write"), ...say("Got it. I crossed those off, and I’ll ask about the rest on Friday.")]],
    [/fail|error/, () => [status(1, "Opening the calendar.", "Calendar"), [1.6, "error", { message: "That one didn’t go through. Try again.", retryable: true }]]],
    [/remind/, () => [status(1.4, "Adding it to your to-dos.", "To-dos"), ...say("I’ll remind you tomorrow at 9."),
      card({ type: "reminder", id: "coffee-beans", title: "Get coffee beans", due: tomorrow(), notes: "The dark roast from Riverside, if they have it" })]],
    [/this week|to-dos/, () => [status(1.2, "Reading this week’s threads.", "Read"), status(3, "Opening Rain garden, from Tuesday.", "Read"),
      status(3, "Looking at your to-dos.", "To-dos"), status(3, "Writing it up."),
      ...say("Four threads moved this week. Two are worth your time.\n\n## Worth a look\n\n| Thread | Day | Why it matters |\n|---|---|---|\n| Rain garden | Tue | The barrels and the low bed are decided |\n| River trip | Mon | Permission slips go home Monday |\n\n## Just a glance\n\n- Autumn reading: you started The Moonstone\n- Day plan: the laundry goes first, then the rest\n\n**One to-do is past due:** buying the rain barrels, from Monday. Want me to move it to Saturday?")]],
    [/saturday|coffee/, () => [status(1, "Checking Saturday’s forecast.", "Web search"), status(2.6, "Looking for coffee near the trail.", "Web search"),
      ...say("Saturday looks dry until about 2, then wind picks up. If you walk, go out early and make coffee the turnaround.\n\nRiverside Coffee opens at 7 and has benches out front."),
      card({ type: "choice", question: "Want a reminder?", options: ["Friday night", "Saturday 6:30am", "No reminder"] })]],
    [/pack|list/, () => [status(1.2, "Reading last trip’s list.", "Read"), ...say("Here’s the list from last time, trimmed to what you actually used."),
      card({ type: "checklist", title: "Weekend bag", items: ["Charger and the short cable", "E-reader", "Running shoes", "Reading glasses", "The good notebook"] })]],
    [/./, () => [status(1.2, "Reading the rain garden thread.", "Read"), status(2.2, "Weighing the two."),
      ...say("Two ways to take this, and they pull in different directions. The barrels are what the class will see working first; the sign-up sheet is simpler to make but nobody will notice it."),
      card({ type: "choice", question: "Which should I draft first?", options: ["The barrel list", "The sign-up sheet", "Both, barrels first"] })]],
  ];

  /** The events of one practice reply. */
  Halfwild.practice = async function* (text, signal) {
    const script = picked[text] ? [status(1, "Writing it down.", "Write"), ...say(picked[text])] : scripts.find(([words]) => words.test(text.toLowerCase()))[1]();
    const started = Date.now(), steps = [[0.4, "accepted", { id: "m_1" }], ...script, [0.3, "done", { id: "m_2" }]];
    for (const [wait, event, data] of steps) {
      await new Promise((on) => { setTimeout(on, wait * 1000); signal.addEventListener("abort", on, { once: true }); });
      if (signal.aborted) return;
      yield { event, data: event === "done" ? { ...data, durationMs: Date.now() - started } : data };
    }
  };

  /** The app's practice threads and to-dos, for a page to start with. */
  Halfwild.sample = () => {
    const clock = (date) => date.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
    const daysAgo = (n) => { const d = new Date(); d.setDate(d.getDate() - n); return n === 1 ? "Yesterday" : d.toLocaleDateString([], { weekday: "short" }); };
    const starters = ["What’s on my to-dos this week?", "Plan a slow Saturday.", "Pack for the weekend."];
    const threads = [
      { title: "Halfwild", main: true, when: "11:18 AM", preview: "Due tomorrow: buy the rain barrels.", messages: [
        { role: "agent", markdown: "Due tomorrow: buy the rain barrels. Corner Hardware has the 50 gallon ones with a lid, and they’re open until 8." }] },
      { title: "Rain garden", pinned: true, when: "10:45 AM", preview: "Here’s the list. Tick them off as they land.", messages: [
        { day: "Yesterday 5:00 PM" },
        { role: "person", text: "Let’s plan the rain garden properly. Start from what the class mapped last spring." },
        { role: "agent", markdown: "Here’s where the rain goes today, and where the garden would change it.\n\n## Today\n\n1. Rain runs off the gym roof\n2. The downspout dumps it on the path by the portable\n3. It sits there for a day, then the custodian sweeps it to the drain\n\nStep 2 is the problem. The path floods after every storm, and about a third of the bed by the fence has washed out.\n\n## With the garden\n\n| Step | Today | With the garden |\n|---|---|---|\n| Catch the water | Nobody | Two barrels at the downspout |\n| Move the overflow | Onto the path | A gravel swale to the low bed |\n| Soak it in | The storm drain | Native plants in the low bed |\n\n> Rain barrels on school grounds need a lid; open standing water isn’t allowed.\n\nThat line is already in the district’s rules, so the plan stays small.",
          cards: [{ type: "choice", question: "How should the class split the work?", options: ["One group per step", "Everyone on every step", "Let them choose"] }] },
        { day: "Today 10:44 AM" },
        { role: "person", text: "The kids’ garden ideas, as a list I can check off" },
        { role: "agent", markdown: "Here’s the list. Tick them off as they land.",
          cards: [{ type: "checklist", title: "Garden ideas", items: ["Ask the shop class to build the barrel stand", "A sign by the bed that says what each plant is", "Measure the slope from the downspout to the fence"] }] }] },
      { title: "Slow Saturday", when: daysAgo(1), preview: "Done. 75 easy, still out the door at 7, so coffee lands at 8:30.", messages: [
        { role: "person", text: "Shorten Saturday’s walk to 75 minutes" },
        { role: "agent", markdown: "Done. 75 easy, still out the door at 7, so coffee lands at 8:30." }] },
      { title: "Autumn reading", when: daysAgo(2), unread: 1, preview: "That’s the part people remember. Collins lets him ramble about his favorite book, and it works.", messages: [
        { role: "person", text: "I just met Betteredge. He’s funny." },
        { role: "agent", markdown: "That’s the part people remember. Collins lets him ramble about his favorite book, and it works." }] },
      { title: "River trip", when: daysAgo(3), preview: "Three exit tickets said the same thing: more time at the water, less on the bus.", messages: [
        { role: "person", text: "What did the class say about the river trip?" },
        { role: "agent", markdown: "Three exit tickets said the same thing: more time at the water, less on the bus." }] },
    ];
    const todos = [
      { group: "Now", title: "Call the dentist about Thursday", why: "You said on your run you’d call before they close", when: clock(new Date(Date.now() - 8 * 60000)) },
      { group: "Today", title: "Bring the bins in", why: "Pickup was this morning", when: "6:00 PM" },
      { group: "Today", title: "Send Priya the reading list", why: "You told Priya Thursday you’d send it this weekend", when: "7:30 PM" },
      { group: "Later", title: "Pick up two bags of potting soil", why: "The fall bulbs arrive Thursday", when: "Tomorrow" },
      { group: "Later", title: "Hang the harbor print", why: "You said you’d hang it once the frame came" },
    ];
    return { starters, threads, todos };
  };
})();
