// ALL of Aika's text on the MAP tab (her daily request) lives in this file.
// Placeholders like {item} / {fp} are filled by fill().
import { fill } from './names';
export { fill };

export const A = {
  alt: 'Aika, dressed as a scavenger',
  cardAria: "Aika's daily request",
  heading: 'AIKA NEEDS',

  loading: 'Aika is checking her list...',
  none: 'Nothing today. Go have fun out there.',
  error: "I can't read my list right now.",
  retry: 'Try again',

  reward: 'Reward',
  rewardFp: '{fp} FP',
  owned: 'You have x{n}',
  notInStash: 'Not in your stash.',
  hint: 'Try {name}. Things wander, though.',

  // phone strip at the top of the MAP tab
  stripLead: 'AIKA NEEDS:',
  stripFp: '· {n} FP',

  linkText: "Link Kick and Discord to deliver. That's where your fire goes.",
  openAccount: 'OPEN ACCOUNT',

  handOver: 'HAND OVER',
  handingOver: 'HANDING OVER...',
  confirmGroup: 'Confirm hand-over',
  confirmText: 'Give up 1 x {item}?',
  confirmYes: 'Hand over',
  confirmCancel: 'Cancel',
  handedOver: "Handed over {item} for {fp} FP. It arrives the next time you chat on Kick while I'm live.",

  done: 'Done today. Next request in {h}h {m}m.',
  doneSoon: 'Done today. A new request is coming in under a minute.',
  donePlain: 'Done today.',

  // errors (never raw server text)
  errGeneric: "I'm not sure that went through. Check here before you try again.",
  errLink: 'I lost your link. Check Kick and Discord in your Account menu.',
  errNotOwned: "I don't see it in your stash.",
  errAlready: "You already brought me today's.",
  errChanged: 'I just changed what I need. Take a look.',
};

/** Her line above the request, one per map day, the same for every player. */
export const ASK_LINES = [
  "I need one of these. Don't ask.",
  "Tonight's set is missing exactly one thing. This.",
  'Dreamed about one of these. Now I need it.',
  'Rebel, if you have this, I have fire.',
  "Don't tell Tallow how well I'm paying for this.",
  "My speaker says it needs this. I don't argue with my speaker.",
];

export const DONE_LINES = [
  'You legend. The fire is on its way.',
  'Perfect. The music lives another day.',
  "That's the one. I owe you a song.",
];
