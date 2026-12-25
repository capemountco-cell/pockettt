import { APP_NAME } from "@/lib/brand";
import { TRIAL_DAYS, WEEKLY_PRICE_LABEL } from "@/lib/pricing";
import type { Faq, Step } from "@/lib/seo";
import type { AnswerSlug, TopicSlug } from "@/lib/content/links";

// The copy of every public page. Rules it was written to, worth keeping:
//   - Say only what the app does today. There is no topic filter, so no page
//     may imply one.
//   - State the price wherever we say "free trial".
//   - No counts, reviews or ratings, and no "no ads" claim: Explore sells
//     positions on its board.

type Head = { title: string; description: string; h1: string; intro: string };

/* ---------------------------------------------------------- how it works */

export const howItWorks = (paywall: boolean): Head & { steps: Step[]; faqs: Faq[] } => ({
  title: `How ${APP_NAME} Works: One Website per Tap`,
  description: `How ${APP_NAME} finds you websites: tap for a site, react, save it or send it on. Five steps, plus answers on accounts, cost and repeats.`,
  h1: `How ${APP_NAME} works`,
  intro: `${APP_NAME} replaces the feed with a button. Each tap opens one website, full screen, and nothing else happens until you tap again.`,
  steps: [
    !paywall
      ? {
          title: "Open the app",
          body: "It runs in your browser, on a phone or a computer. There is nothing to install and you don't need an account to start.",
        }
      : {
          title: "Start your trial",
          body: `Create an account with an email address and password, then start the ${TRIAL_DAYS}-day free trial. A card is required, and it is ${WEEKLY_PRICE_LABEL} a week after the trial unless you cancel.`,
        },
    {
      title: "Tap the center button",
      body: "The round button in the middle of the bottom bar brings up a website. If the site allows it, you use the real page right there. If it doesn't, you get a preview card with an Open site button.",
    },
    {
      title: "React to it",
      body: "Tap React and choose I like it, Not for me or Don't show this again. Likes pull similar sites towards you, and some of what you see stays random so it doesn't narrow to one subject.",
    },
    {
      title: "Keep it or pass it on",
      body: "Save a site and it waits in your History. Send to copies the link, opens your phone's share menu or delivers it to a friend's inbox in the app.",
    },
    {
      title: "Tap again",
      body: "The next site replaces the last one. Went too fast? The back control returns to the site you just left.",
    },
  ],
  faqs: [
    {
      q: "Will I see the same website twice?",
      a: "Not in the normal run. Sites you have been shown are left out of your queue until you have been through everything and choose to start over.",
    },
    {
      q: "Can I choose a topic?",
      a: "No, there is no topic menu. Your reactions do that job: like what you want more of, and tap Not for me on what you don't.",
    },
    {
      q: "Can I submit a website?",
      a: "Yes. Tap Submit a site in the bottom bar and paste the address. Personal sites, blogs, shops and shortened links are asked to buy a place on the Explore board instead of joining for free.",
    },
    {
      q: "What about adult websites?",
      a: "They are kept behind a content warning, so nothing opens until you say so. You can turn the warning off in Settings.",
    },
  ],
});

/* ------------------------------------------------------------------- why */

type WhyPage = Head & {
  reasons: Step[];
  columns: string[];
  rows: Array<{ label: string; cells: string[] }>;
  faqs: Faq[];
};

export const why = (paywall: boolean): WhyPage => ({
  title: `Why ${APP_NAME}? Browse the Web Without a Feed`,
  description: `Why use ${APP_NAME} over a feed, a search box or a free random button: one website at a time, and an honest list of trade-offs.`,
  h1: `Why ${APP_NAME}?`,
  intro: `Search is good when you know what you want. Feeds are good at keeping you scrolling. ${APP_NAME} is for the time in between, when you want the web to show you something and then let you look at it.`,
  reasons: [
    {
      title: "One site gets your whole screen",
      body: "There is no list to skim and nothing queued up underneath. You look at a site or you leave it, and either is a decision you made.",
    },
    {
      title: "You visit places, not posts",
      body: "What opens is a website someone built, not a screenshot of it or a comment about it.",
    },
    {
      title: "It learns from what you tell it",
      body: "Likes and passes shape what comes next. A share of every batch stays random, so there is still room for a surprise.",
    },
    !paywall
      ? {
          title: "You can just start",
          body: "Open the app and tap. There is no sign-up form in front of the first website.",
        }
      : {
          title: "The price is on the front page",
          body: `${TRIAL_DAYS} days free, then ${WEEKLY_PRICE_LABEL} a week. You can cancel from the menu without writing to anyone.`,
        },
  ],
  columns: [APP_NAME, "Social feeds", "Search engines", "Free random buttons"],
  rows: [
    {
      label: "What you get",
      cells: ["One website", "A stream of posts", "A list of links", "One website"],
    },
    {
      label: "Starts with",
      cells: ["A tap", "Scrolling", "A question", "A click"],
    },
    {
      label: "Learns your taste",
      cells: ["Yes, from reactions", "Yes, from behavior", "Partly", "Usually not"],
    },
    {
      label: "Save and send",
      cells: ["Built in", "Built in", "Bookmarks", "Usually not"],
    },
    {
      label: "Account",
      cells: [
        paywall ? "Required" : "Optional",
        "Usually required",
        "Not required",
        "Usually not required",
      ],
    },
    {
      label: "Cost",
      cells: [
        paywall ? `${WEEKLY_PRICE_LABEL}/week after trial` : "Free",
        "Usually free",
        "Free",
        "Free",
      ],
    },
  ],
  faqs: [
    {
      q: `Who is ${APP_NAME} not for?`,
      a: "Anyone who already knows what they are looking for, since a search engine will be faster, and anyone who only wants a random site now and then, since a free button will do.",
    },
    !paywall
      ? {
          q: `How does ${APP_NAME} make money?`,
          a: "Site owners can buy a position on the Explore board, and each bought position shows the amount paid.",
        }
      : {
          q: "Why does it cost money?",
          a: `${APP_NAME} is paid for by a subscription: ${WEEKLY_PRICE_LABEL} a week after a ${TRIAL_DAYS}-day free trial. Site owners can also buy a position on the Explore board, and each bought position shows the amount paid.`,
        },
    {
      q: "Does it work on a phone?",
      a: "Yes. It was designed for a phone screen first and runs in the browser, so there is nothing to install. It works on a computer too.",
    },
  ],
});

/* --------------------------------------------------------------- answers */

export type AnswerPage = Head & {
  sections: Array<{ title: string; body: string[] }>;
  faqs: Faq[];
  sources?: Array<{ label: string; href: string }>;
  notice?: string;
};

const FREE_PAGE: AnswerPage = {
  title: `Is ${APP_NAME} Free? What It Costs to Use`,
  description: `Yes, ${APP_NAME} is free to use. What you can do without an account, what an account adds and what site owners can pay for.`,
  h1: `Is ${APP_NAME} free?`,
  intro: `Yes. You can open ${APP_NAME} and start tapping without paying, adding a card or making an account.`,
  sections: [
    {
      title: "What an account adds",
      body: [
        "An account gives you an inbox, so a friend can send you a site inside the app. You can open, like and save sites without one.",
      ],
    },
    {
      title: "What people can pay for",
      body: [
        "Site owners can buy a position on the Explore board. Each bought position shows the amount paid.",
      ],
    },
  ],
  faqs: [
    {
      q: "Do I need a payment card?",
      a: "No. Using the app does not ask for one.",
    },
    {
      q: "I subscribed earlier. Am I still being charged?",
      a: "Yes, until you cancel. Sign in, open the menu and tap Manage subscription to cancel it on the billing page.",
    },
  ],
};

export const answerPages = (paywall: boolean): Record<AnswerSlug, AnswerPage> => ({
  "is-it-free": !paywall
    ? FREE_PAGE
    : {
        title: `Is ${APP_NAME} Free? Price and Trial Explained`,
        description: `${APP_NAME} is free for ${TRIAL_DAYS} days, then ${WEEKLY_PRICE_LABEL} a week. What the trial needs, when you are charged and how to cancel.`,
        h1: `Is ${APP_NAME} free?`,
        intro: `No, not after the trial. ${APP_NAME} is free for the first ${TRIAL_DAYS} days, then costs ${WEEKLY_PRICE_LABEL} a week until you cancel.`,
        sections: [
          {
            title: "What happens when you start",
            body: [
              "You create an account and enter a card at checkout. Nothing is charged that day.",
              `When the ${TRIAL_DAYS} days are up, the first ${WEEKLY_PRICE_LABEL} is taken and the subscription renews weekly.`,
            ],
          },
          {
            title: "How to avoid being charged",
            body: [
              "Open the menu, tap Manage subscription and cancel before the trial ends. You do it yourself on the billing page.",
            ],
          },
        ],
        faqs: [
          {
            q: "Do I need a card for the free trial?",
            a: "Yes. The card is collected when the trial starts and is charged only if you are still subscribed when it ends.",
          },
          {
            q: "Can I have a second free trial?",
            a: "No. Each account gets one trial. After that, subscribing again starts at the weekly price.",
          },
          {
            q: "Is there a free version?",
            a: `No. The app needs an active trial or subscription. The pages that explain ${APP_NAME}, like this one, are open to everyone.`,
          },
        ],
      },
  "does-it-still-exist": {
    title: `Does ${APP_NAME} Still Exist? Which App This Is`,
    description: `Yes, this ${APP_NAME} is online. It is a website discovery app and is not connected to any other app that has used the name.`,
    h1: `Does ${APP_NAME} still exist?`,
    intro: `Yes, this ${APP_NAME} is online and open to new people. It is a website discovery app, and it is not connected to any other app or company that has used the same name.`,
    sections: [
      {
        title: "If you came looking for a different app",
        body: [
          `${APP_NAME} is a common name. If you had an account with another app called ${APP_NAME}, this is not that service and it is not a continuation of it.`,
          "We don't have your old account, your saved articles or your export, and we can't recover them. The company that ran that app is the one to ask.",
        ],
      },
      {
        title: `What this ${APP_NAME} does`,
        body: [
          "You tap a button and one website opens, full screen. You can like it, save it, comment on it or send it to someone, then tap for the next one.",
        ],
      },
    ],
    faqs: [
      {
        q: "Can I still log in?",
        a: "Yes, if you made your account here. Choose to sign in from the app and use the same email address. An account from any other app will not work.",
      },
      {
        q: "Can I import my old saves?",
        a: "No. There is no import, and no link to any other service's data. You can add addresses to your History one at a time.",
      },
      {
        q: `Is this ${APP_NAME} run by the same people as another app?`,
        a: "No. It is an independent product with no affiliation to any other app of the same name.",
      },
    ],
  },
  "what-happened-to-stumbleupon": {
    title: `What Happened to StumbleUpon? Does It Still Exist? | ${APP_NAME}`,
    description:
      "StumbleUpon shut down on June 30, 2018 and pointed its users to Mix. What it was, why people remember it, and whether you can still log in.",
    h1: "What happened to StumbleUpon?",
    intro:
      "StumbleUpon shut down on June 30, 2018, after about 16 years. Its co-founder Garrett Camp announced the closure that May and pointed users to Mix, a separate discovery service he was also behind.",
    sections: [
      {
        title: "What it was",
        body: [
          "StumbleUpon was a button that took you to a web page you hadn't asked for. You gave the page a thumbs up or down, and those votes shaped what the button showed you next.",
          "It started in the early 2000s, while its founders were at the University of Calgary. At closure, Camp said it had been used by around 40 million people.",
        ],
      },
      {
        title: "A short timeline",
        body: [
          "2001 to 2002: StumbleUpon is founded. Sources differ on which year to count.",
          "2007: eBay buys it for a reported $75 million.",
          "2009: Its founders and other investors buy it back.",
          "2015: Camp takes a majority stake again.",
          "June 30, 2018: The service closes.",
        ],
      },
      {
        title: "If what you miss is the button",
        body: [
          `The habit is simple: press something, land somewhere new. ${APP_NAME} is a separate, independent app built around the same kind of moment. One tap opens one website, full screen.${paywall ? ` It needs an account and costs ${WEEKLY_PRICE_LABEL} a week after a ${TRIAL_DAYS}-day free trial.` : ""}`,
        ],
      },
    ],
    faqs: [
      {
        q: "Does StumbleUpon still exist?",
        a: "Not as the service people remember, which closed on June 30, 2018. When we checked in December 2026, stumbleupon.com still loaded, but the page directed visitors to Mix.",
      },
      {
        q: "Can I still log in to my StumbleUpon account?",
        a: "The original service is closed. Before it shut, members could register with Mix and import their favorites, interests and tags. If you did that, Mix is the place to ask about them.",
      },
      {
        q: `Is ${APP_NAME} connected to StumbleUpon?`,
        a: `No. ${APP_NAME} is independent and has no affiliation with StumbleUpon or Mix. StumbleUpon accounts, likes and lists do not carry over to it.`,
      },
    ],
    sources: [
      {
        label: "TechCrunch: So long, StumbleUpon (May 2018)",
        href: "https://techcrunch.com/2018/05/24/so-long-stumbleupon",
      },
      {
        label: "VentureBeat: StumbleUpon is closing down after 16 years (May 2018)",
        href: "https://venturebeat.com/2018/05/24/stumbleupon-is-closing-down-after-16-years/",
      },
      { label: "Wikipedia: StumbleUpon", href: "https://en.wikipedia.org/wiki/StumbleUpon" },
    ],
    notice: `StumbleUpon and Mix are trademarks of their respective owners. ${APP_NAME} is not affiliated with, sponsored by or endorsed by them.`,
  },
});

/* ---------------------------------------------------------------- topics */

export type TopicPage = Head & {
  tips: Step[];
  /** Settings that exist in the app, and what to put them on for this use. */
  settings: string;
  steps: Step[];
  faqs: Faq[];
};

export const topicPages = (paywall: boolean): Record<TopicSlug, TopicPage> => ({
  "random-website-button": {
    title: `Random Website Button: One Tap, One Site | ${APP_NAME}`,
    description:
      "A random website button that opens one hand-picked site at a time, remembers what you have seen and learns from what you like.",
    h1: "A random website button that remembers you",
    intro: `Most random buttons forget you the moment you press them. ${APP_NAME} keeps track, so you aren't sent back to a site you have already seen, and the sites you like affect the ones that follow.`,
    tips: [
      {
        title: "Give each site ten seconds",
        body: "A lot of good sites open on a plain front page. Scroll or click once before you decide.",
      },
      {
        title: "Use Not for me freely",
        body: "Tapping past a site doesn't say why. A reaction does, and it takes a moment.",
      },
      {
        title: "Go back when you overshoot",
        body: "If you tapped on too quickly, the back control returns to the last site.",
      },
    ],
    settings:
      "Choose the Modern bottom bar in Settings. It floats and gets out of the way, which leaves more room for the site.",
    steps: [
      {
        title: "Open the app",
        body: paywall
          ? "Sign in on the home page, or start the free trial."
          : "It opens in your browser, with nothing to install.",
      },
      { title: "Tap the round button", body: "One website opens, full screen." },
      { title: "React, then tap again", body: "The next site takes its place." },
    ],
    faqs: [
      {
        q: "Is it truly random?",
        a: "Partly. Your likes and passes weight most of what you see, and a share of each batch is picked at random so you still get surprises.",
      },
      {
        q: "Can the button open any site on the internet?",
        a: `No. It draws from ${APP_NAME}'s own catalogue, not from every address online.`,
      },
    ],
  },
  "cool-websites": {
    title: `Cool Websites to Visit, One at a Time | ${APP_NAME}`,
    description:
      "Skip the long lists of cool websites. See one at a time, full screen, and keep the ones worth going back to.",
    h1: "Cool websites, one at a time",
    intro: `Lists of cool websites have a problem: you open six tabs, skim them all and remember none. ${APP_NAME} shows you one, lets you use it, and waits until you are ready for another.`,
    tips: [
      {
        title: "Save first, sort later",
        body: "If a site makes you pause, save it. History keeps it for when you have more time.",
      },
      {
        title: "Turn the sound on",
        body: "Some of the best small sites are instruments, radios and toys. They are quiet until you press something.",
      },
      {
        title: "Try the odd ones on a computer",
        body: "Experimental sites are sometimes built for a mouse. Save them on your phone and open them on a bigger screen.",
      },
    ],
    settings:
      "Pick a theme color you like in Settings. It changes the bars around the site and leaves the site itself alone.",
    steps: [
      { title: "Tap for a site", body: "It fills the screen, with no list beside it." },
      { title: "Play with it", body: "Where the site allows embedding, it works right there." },
      { title: "Save the good ones", body: "They collect in History." },
    ],
    faqs: [
      {
        q: "What makes a website cool?",
        a: "Usually that someone cared about it: an unusual idea, a well-made toy, a strange archive or a tool that does one thing nicely. Likes from people using the app also help a site get seen.",
      },
      {
        q: "Can I see which sites people like most?",
        a: "Yes. The Explore board ranks sites by likes and dislikes, with a lift for newer ones. Bought positions sit at the top and show their price.",
      },
    ],
  },
  "websites-when-bored": {
    title: `Websites to Visit When You're Bored | ${APP_NAME}`,
    description:
      "Bored and tired of scrolling? Tap once, get one website, and stop whenever you like. There is no feed pulling you further in.",
    h1: "Websites to visit when you're bored",
    intro: `Being bored with a phone usually ends in a feed you didn't mean to open. ${APP_NAME} gives you one website and then stops. You carry on only if you tap.`,
    tips: [
      {
        title: "Set a number, not a timer",
        body: "Decide on five sites before you start. It is easier to keep to than ten minutes.",
      },
      {
        title: "Do something on the site",
        body: "Draw on it, play it, or read one whole page. Boredom goes faster when you are doing something.",
      },
      {
        title: "Send one to somebody",
        body: "A strange website is a better hello than hey.",
      },
    ],
    settings: `Add ${APP_NAME} to your home screen from your browser's share or menu button, so it is as close as the apps you usually open.`,
    steps: [
      { title: "Tap once", body: "You get one site." },
      {
        title: "Stay or leave",
        body: "Either answer is fine, and a reaction helps the next pick.",
      },
      { title: "Send the best one", body: "Use Send to for a link, a share or a friend's inbox." },
    ],
    faqs: [
      {
        q: "What can I do online when I'm bored that isn't social media?",
        a: `Browser games, live maps, drawing toys, odd archives and small tools are all good for a few minutes. ${APP_NAME} is a way to come across sites without having to think of a search first.`,
      },
      {
        q: "Will it keep sending me notifications?",
        a: "No. The app doesn't send push notifications. It waits until you open it.",
      },
    ],
  },
  "interesting-websites": {
    title: `Interesting Websites You Haven't Seen | ${APP_NAME}`,
    description:
      "Find interesting websites you wouldn't have searched for. Sites you've been shown stay out of your queue, and your likes steer the rest.",
    h1: "Interesting websites you haven't seen yet",
    intro: `You can't search for something you don't know exists. ${APP_NAME} starts at the other end: it shows you a website, and you find out whether you are interested.`,
    tips: [
      {
        title: "Like for the subject, not the polish",
        body: "Plain pages can be the most interesting ones. Like them if you want more on that subject.",
      },
      {
        title: "Read the comments",
        body: "Each site has its own comments under React. Someone may have found the good part already.",
      },
      {
        title: "Don't trim too hard",
        body: "Passing on everything outside your usual taste makes for a narrower app. Leave some doors open.",
      },
    ],
    settings:
      "Leave the content warning on if you browse around other people. Adult sites stay covered until you choose to open them.",
    steps: [
      { title: "Tap for a site", body: "No search term needed." },
      { title: "Tell it what you think", body: "I like it, Not for me, or Don't show this again." },
      { title: "Look back later", body: "Saved sites are in History." },
    ],
    faqs: [
      {
        q: "Does it show the same popular sites as everyone else?",
        a: "Likes help a site, but they don't decide everything. Your own reactions count, and part of each batch is random, so two people see different things.",
      },
      {
        q: "Can I tell it to never show a site again?",
        a: "Yes. Tap React, then Don't show this again.",
      },
    ],
  },
  "useful-websites": {
    title: `Useful Websites Worth Keeping | ${APP_NAME}`,
    description:
      "Come across useful websites you didn't know to look for, try them on the spot and save the ones you'll need again.",
    h1: "Useful websites worth keeping",
    intro:
      "The most useful sites are often small: a converter without pop-ups, a clear reference table, a tool that does one job. They are hard to search for because you don't know they exist until you see one.",
    tips: [
      {
        title: "Test it with a real job",
        body: "Give the tool something you need done this week. You will know in a minute whether it is a keeper.",
      },
      {
        title: "Save it before you need it",
        body: "You rarely need a tool on the day you find it. Saving is what makes it useful later.",
      },
      {
        title: "Check before you upload",
        body: "Look for who runs a site and what it does with files before giving it anything private.",
      },
    ],
    settings:
      "Add tools you already rely on to History by pasting their address, so new finds and old favorites sit together.",
    steps: [
      { title: "Tap through a few sites", body: "Tools turn up among everything else." },
      { title: "Like the tools", body: "It nudges similar sites towards you." },
      { title: "Save the keepers", body: "Reopen them from History when the job comes up." },
    ],
    faqs: [
      {
        q: "Can I ask for only tools?",
        a: "No, there is no category filter. Liking tools and passing on the rest will tilt the mix, but it stays a mix.",
      },
      {
        q: "Does the app check that every tool is safe?",
        a: "Submitted links go through checks, and you can report spam from the React menu. Those are other people's websites, though, so use the same care you would anywhere online.",
      },
    ],
  },
  "learn-something-new": {
    title: `Learn Something New Online Every Day | ${APP_NAME}`,
    description:
      "A small daily habit: open one website you didn't choose, learn one thing from it, and save it if it was good.",
    h1: "Learn something new, one website a day",
    intro:
      "You don't need a course to learn something today. You need one good page on a subject you wouldn't have picked. That is easier when something else does the picking.",
    tips: [
      {
        title: "Attach it to something you already do",
        body: "With coffee, on the train, after lunch. One site, then close it.",
      },
      {
        title: "Say what you learned",
        body: "Leave it as a comment on the site or tell a friend. If you can't, look a little longer.",
      },
      {
        title: "Follow one link",
        body: "Good pages point to other good pages. One step past the first is often the best part.",
      },
    ],
    settings: "Add the app to your home screen and put it beside something you open every morning.",
    steps: [
      { title: "Tap once a day", body: "Take what comes, or tap on if you already know it." },
      { title: "Find one fact", body: "Something you could repeat at dinner." },
      { title: "Save or send it", body: "History keeps it, and Send to passes it on." },
    ],
    faqs: [
      {
        q: "Is this a learning app?",
        a: `No. ${APP_NAME} has no lessons, streaks or tests. It shows you websites, and some of them will teach you something.`,
      },
      {
        q: "Can I trust what I read?",
        a: "Treat it like anything else online. These are independent websites, so check a surprising claim against a second source.",
      },
    ],
  },
  "design-inspiration": {
    title: `Website Design Inspiration in the Wild | ${APP_NAME}`,
    description:
      "See real websites at full size, not cropped thumbnails. A quick way for designers to collect references they can click through.",
    h1: "Website design inspiration you can click",
    intro:
      "Galleries show the same polished screenshots to everyone. A live website shows you the rest: how it loads, how it scrolls, what the menu does on a phone and where it falls apart.",
    tips: [
      {
        title: "Judge it on a phone",
        body: "Many layouts are drawn wide and squeezed later. Seeing the small version first tells you who planned for it.",
      },
      {
        title: "Note one thing per site",
        body: "A type pairing, a hover, a footer. One detail you can name beats a folder of nice pictures.",
      },
      {
        title: "Save the ugly ones too",
        body: "A site that works in spite of its looks is worth studying.",
      },
    ],
    settings:
      "Use the Modern bottom bar and the default theme. A black, quiet frame gives you the clearest view of someone else's colors.",
    steps: [
      { title: "Tap for a live site", body: "Framed at full size where the site allows it." },
      { title: "Scroll, tap, resize", body: "Try the real thing, not a picture of it." },
      { title: "Save references", body: "Build a set in History and send it to your team." },
    ],
    faqs: [
      {
        q: "Is it only design sites?",
        a: "No. You will see all kinds of websites, which is part of the point: references from outside the usual galleries. Liking well-designed sites will bring more like them.",
      },
      {
        q: "Why do some sites show a preview card?",
        a: "Some sites don't allow themselves to be displayed inside another page. For those you get a card with an Open site button that loads the original in a new tab.",
      },
    ],
  },
  "hidden-gems": {
    title: `Hidden Gem Websites From the Small Web | ${APP_NAME}`,
    description:
      "Find hidden gem websites that search results bury: odd projects, small archives and one-person ideas, shown one at a time.",
    h1: "Hidden gem websites, away from page one",
    intro:
      "Search results favor sites that are good at being found. Plenty of good ones aren't: a one-person archive, a finished project nobody promoted, a page that has stayed online for years because its owner likes it.",
    tips: [
      {
        title: "Be patient with old pages",
        body: "Tiny text and a tiled background don't mean the content is thin. Often it is the reverse.",
      },
      {
        title: "Leave a comment",
        body: "A quiet site with one good comment gives the next person a reason to stay.",
      },
      {
        title: "Submit what you know",
        body: "If you know a site that deserves more visitors, tap Submit a site and paste the address.",
      },
    ],
    settings:
      "Choose the Modern bottom bar in Settings. Small sites are often laid out at one fixed width, so the extra room helps.",
    steps: [
      { title: "Tap for a site", body: "Large or tiny, each one gets the full screen." },
      { title: "Look around", body: "Small sites tend to hide their best page." },
      { title: "Add your own find", body: "Use Submit a site in the bottom bar." },
    ],
    faqs: [
      {
        q: "Can I submit my own website?",
        a: "You can, but personal sites, blogs and shops are asked to buy a place on the Explore board. The free catalogue is meant for sites people recommend, not ones they own.",
      },
      {
        q: "Why are small websites hard to find?",
        a: "Search engines lean on links and popularity, and small sites have little of either. They are usually found by recommendation or by chance.",
      },
    ],
  },
});
