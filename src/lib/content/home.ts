import { APP_NAME } from "@/lib/brand";
import { TRIAL_DAYS, WEEKLY_PRICE_LABEL } from "@/lib/pricing";
import type { Faq } from "@/lib/seo";

// The owner asked for this wording (2026-12-25), and for no price in the
// search result. It is their exception to the brand-neutrality rule.
export const HOME_TITLE = `${APP_NAME}: A StumbleUpon Alternative for Cool New Sites`;
export const HOME_DESCRIPTION = `When you need to stumble upon a new cool site, tap once. ${APP_NAME} opens one hand-picked website, full screen. Save it, send it on, tap again.`;

const PAID_FAQS: Faq[] = [
  {
    q: `How much does ${APP_NAME} cost?`,
    a: `The first ${TRIAL_DAYS} days are free, then it is ${WEEKLY_PRICE_LABEL} a week until you cancel. You need an account and a payment card to start the trial.`,
  },
  {
    q: "How do I cancel?",
    a: "Open the menu and tap Manage subscription. That takes you to the billing page, where you can cancel yourself. Cancel before the trial ends and you are not charged.",
  },
];

const FREE_FAQS: Faq[] = [
  {
    q: `Do I need an account to use ${APP_NAME}?`,
    a: "No. Open the app and tap the button. An account is there if you want an inbox, so friends can send you sites.",
  },
];

/** The cost and account answers depend on whether the paywall is on. */
export const homeFaqs = (paywall: boolean): Faq[] => [
  {
    q: `What is ${APP_NAME}?`,
    a: `${APP_NAME} is a web app that shows you one website at a time. You tap a button, a site opens full screen, and you decide whether to like it, save it, send it to someone or move on. There is no feed to scroll.`,
  },
  {
    q: `Is ${APP_NAME} a StumbleUpon alternative?`,
    a: `Yes. If you miss pressing a button and landing somewhere new, that is what ${APP_NAME} does. It is an independent app and is not affiliated with StumbleUpon, which closed in 2018.`,
  },
  ...(paywall ? PAID_FAQS : FREE_FAQS),
  {
    q: "Do I need to install anything?",
    a: `No. ${APP_NAME} runs in the browser on your phone or computer. You can add it to your home screen if you want it to open like an app.`,
  },
];
