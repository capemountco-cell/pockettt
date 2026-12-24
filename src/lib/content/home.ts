import { APP_NAME } from "@/lib/brand";
import { TRIAL_DAYS, WEEKLY_PRICE_LABEL } from "@/lib/pricing";
import type { Faq } from "@/lib/seo";

export const HOME_TITLE = `Discover Cool Random Websites in One Tap | ${APP_NAME}`;
export const HOME_DESCRIPTION = `Tap once for one hand-picked website, full screen. Save it, send it on, tap again. ${TRIAL_DAYS} days free, then ${WEEKLY_PRICE_LABEL} a week.`;

export const HOME_FAQS: Faq[] = [
  {
    q: `What is ${APP_NAME}?`,
    a: `${APP_NAME} is a web app that shows you one website at a time. You tap a button, a site opens full screen, and you decide whether to like it, save it, send it to someone or move on. There is no feed to scroll.`,
  },
  {
    q: `How much does ${APP_NAME} cost?`,
    a: `The first ${TRIAL_DAYS} days are free, then it is ${WEEKLY_PRICE_LABEL} a week until you cancel. You need an account and a payment card to start the trial.`,
  },
  {
    q: "How do I cancel?",
    a: "Open the menu and tap Manage subscription. That takes you to the billing page, where you can cancel yourself. Cancel before the trial ends and you are not charged.",
  },
  {
    q: "Do I need to install anything?",
    a: `No. ${APP_NAME} runs in the browser on your phone or computer. You can add it to your home screen if you want it to open like an app.`,
  },
];
