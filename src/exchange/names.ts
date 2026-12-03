// ALL player-facing text of Uncle Tallow's Exchange tab lives in this file (strings and his dialogue lines),
// so wording can be changed in one place. Placeholders like {n} / {fp} / {rp} are filled by fill().
import { fill } from '../map/names';
export { fill };

export const X = {
  // portrait + headings
  portraitAlt: 'Uncle Tallow, the convoy broker',
  portraitAria: 'Trader portrait',
  portraitPending: 'portrait pending',
  traderName: 'UNCLE TALLOW',
  traderTag: 'Convoy broker · fire & other debts',
  postHeading: 'EXCHANGE POST',
  dialogueAria: 'Dialogue',
  kickChip: 'Kick linked',
  skipAria: 'Uncle Tallow is speaking. Activate to skip the typing.',
  skipHint: 'click to skip',

  // locked: Kick missing
  lockKickAria: 'Kick account required',
  lockKickHead: 'KICK LINK REQUIRED',
  lockKickSub: 'MAP + STASH ARE OPEN',
  lockKickTitleA: 'Link your ',
  lockKickTitleB: 'Kick',
  lockKickTitleC: ' account to trade with Uncle Tallow',
  lockKickP1: 'Fire Points are delivered to your Kick chat name. Once linked, they arrive in Kick chat the next time you chat during a live stream.',
  lockKickP2: "Uncle Tallow's exchange and his daily request stay shut until he knows where to send the fire. Your map, sweeps and stash are not affected.",
  lockKickNeedsDiscord: 'Your Discord account has to be linked too (Account menu).',
  linkKick: 'LINK KICK',
  redirecting: 'REDIRECTING...',
  openingKick: 'Opening Kick...',
  kickStartFailed: 'Could not start the Kick connect flow. Try again.',
  teaseTitle: 'DAILY REQUEST',
  teaseText: '█████ ███████ · +? FP',

  // locked: Discord missing
  lockDiscordAria: 'Discord account required',
  lockDiscordHead: 'DISCORD LINK REQUIRED',
  lockDiscordSub: 'KICK LINKED · MAP + STASH ARE OPEN',
  lockDiscordTitleA: 'Link your ',
  lockDiscordTitleB: 'Discord',
  lockDiscordTitleC: ' account too',
  lockDiscordP1: 'Uncle Tallow needs both your Kick and your Discord linked before he opens the books. Kick is where the fire is delivered; Discord is how he knows you are you.',
  lockDiscordP2: 'You can link Discord from the Account menu. Your map, sweeps and stash are not affected.',
  openAccount: 'OPEN ACCOUNT',

  // exchange section
  exAria: 'Rebel Points to Fire Points',
  exHead: 'EXCHANGE',
  exRate: '{rp} RP = 1 FP',
  exFlav: 'Rebel Points in, Fire Points out. The fire arrives later.',
  exQtyAria: 'Fire Points to buy',
  exQtyInput: 'Fire Points to buy',
  exMinus: 'Buy one fewer Fire Point',
  exPlus: 'Buy one more Fire Point',
  exFp: 'FP',
  exCost: 'Cost',
  exBal: 'Your RP',
  exBuy: 'TRADE {rp} RP FOR {fp} FP',
  exBuyNeed: 'NEED {rp} RP',
  exBuying: 'TRADING...',
  exConfirmGroup: 'Confirm trade',
  exConfirmText: 'Trade {rp} RP for {fp} FP?',
  exCap: 'Daily limit',
  exCapFp: '{fp} FP',
  exRateChecking: 'Checking the rate…',
  exRateFailed: 'Could not check the rate.',
  exRateRetry: 'Try again',
  exRateChanged: 'Uncle Tallow changed his rate. Check the new price.',
  reqChanged: "Tallow's request just changed. Take a look.",
  reqDonePlain: 'Done today.',
  exNotEnough: 'Not enough Rebel Points for that trade.',
  reqAlready: 'You already handed this in today.',
  confirmYes: 'Trade',
  confirmCancel: 'Cancel',
  traded: 'Traded {rp} RP for {fp} FP.',

  // pending FP
  pendingSome: "{fp} FP waiting. Uncle Tallow's runner pays it the next time you chat on Kick while Aika is live.",
  pendingNone: 'No FP waiting.',
  pendingUnknown: 'Could not check your waiting FP right now.',
  pendingRetry: 'Check again',

  // daily request
  reqAria: 'Daily request',
  reqHead: 'DAILY REQUEST',
  reqSub: 'SAME FOR EVERYONE TODAY',
  reqLoading: 'Uncle Tallow is checking his list...',
  reqError: "Could not read today's request.",
  reqNone: 'No request today. Even brokers get a day off.',
  reqRetry: 'Try again',
  reqReward: 'Reward',
  reqRewardFp: '{fp} FP',
  reqOwned: 'You have',
  reqOwnedN: 'x{n}',
  reqNotOwned: 'Not in your stash.',
  reqDone: 'Done today. Next request in {h}h {m}m.',
  reqDoneSoon: 'Done today. A new request is coming in under a minute.',
  handOver: 'HAND OVER',
  handingOver: 'HANDING OVER...',
  handOverDone: 'DONE TODAY',
  handOverConfirmGroup: 'Confirm hand-over',
  handOverConfirmText: 'Give up 1 x {item}?',
  handOverYes: 'Hand over',
  handedOver: 'Handed over {item} for {fp} FP.',

  // errors (never raw server text)
  errGeneric: 'That did not go through. Try again in a moment.',
  errLink: 'Uncle Tallow lost your link. Check Kick and Discord in your Account menu.',
  errCap: "You have reached today's trade limit.",
};

/** Uncle Tallow's lines. Several per situation; they rotate. */
export const TALLOW = {
  greeting: [
    'Back again. Good. Fire does not sell itself, and neither do I.',
    'Pull up a crate. Rebel Points on the left, fire on the right, Uncle Tallow in the middle.',
    'Ah, a customer. Mind the jars. They are not all empty.',
  ],
  afterTrade: [
    'Done. A runner is already lacing his boots.',
    'Pleasure. Your fire is in the ledger, in my best handwriting, which is not saying much.',
    'Sold. Stay close to the chat and keep it warm.',
  ],
  afterHandOver: [
    'Exactly what I asked for. Gerald, mark it down. No, the other column.',
    'That will do nicely. A man of his word, a rare thing out here.',
    'Perfect. Do not ask what I do with it. Nobody ever likes the answer.',
  ],
  notEnoughRp: [
    'Your pockets sing a sad song, friend. Sweep some junk and come back.',
    'Not enough Rebel Points. I am a broker, not a charity.',
  ],
  alreadyDone: [
    'One favour a day, friend. My shelves are full. Come back when the day turns over.',
    'You already did me a good turn today. Do not get greedy.',
  ],
  notOwned: [
    'You are not carrying what I asked for. Check the stash, then check it again.',
    'Empty hands do not make a deal. Find the thing and come back.',
  ],
  linkLost: [
    'I seem to have lost your address. Check your Kick and Discord links and we will talk.',
  ],
  trouble: [
    'The ledger got smudged. Give it a moment and try again.',
    'Something rattled loose in the cart. Try that once more.',
  ],
  rateChanged: [
    'Prices moved while you were counting. Have another look before we shake on it.',
  ],
  requestChanged: [
    'Ah, I changed my mind about what I need. Have a look at the list again.',
  ],
  cap: [
    'That is enough fire for one day. Come back tomorrow, friend.',
  ],
  locked: [
    'I do not deal with strangers. Tell me where to send the fire and we will talk.',
    'No name, no fire. Show me your Kick handle, friend. A convoy needs an address.',
    'Fire without a destination is just a fire. Link your Kick and I will know where to send yours.',
  ],
  lockedDiscord: [
    'I have your Kick, but a broker wants two names on the crate. Link your Discord too.',
  ],
};

export type TallowKind = keyof typeof TALLOW;
