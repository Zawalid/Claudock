export const faq = [
  {
    q: 'Is Claudock made by Anthropic?',
    a: "No. It is an independent app. Claude is Anthropic's product and name.",
  },
  {
    q: 'Is it free?',
    a: 'Yes. It is free and open source under the MIT licence, with no paid tier and no account of its own.',
  },
  {
    q: 'Does it see my password?',
    a: "No. You sign in inside Claude's own app. Claudock does not read your password or sign-in tokens. It does read the email and plan name Claude Code saved, to label each account.",
  },
  {
    q: 'Can two accounts be open at the same time?',
    a: 'Yes. Each extra account gets its own app in your Applications folder, its own data folder and its own Terminal command.',
  },
  {
    q: 'What happens to the account I already use?',
    a: 'It stays as it is and becomes your main account. Claudock refuses to write into an account that is open, backs up what it replaces and moves what it removes to the Trash. It is still young software, so take a backup before your first changes.',
  },
  {
    q: 'Does it include chats from claude.ai?',
    a: 'No. Claudock works with Claude Code conversations, from the desktop app and from Terminal. Chats on claude.ai are not stored on your Mac.',
  },
  {
    q: 'Where do the limit numbers come from?',
    a: "From your own Claude Code. Claudock asks it for /usage for each account whose Terminal command you have signed in to, which gives the percentages and when they reset. For an account it cannot ask, it shows what that account's Claude app last saved on your Mac, with reset times estimated.",
  },
  {
    q: 'Can I rename a project folder without losing its history?',
    a: "Yes. On a project's page choose Rename folder, and Claudock renames it and brings its conversations, memory and settings along. Close the apps and sessions using it first. Words already written inside old conversations keep the old path.",
  },
];
