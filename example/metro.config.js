// Resolves @snag/react-native from the parent folder (a file: dependency) while keeping one copy of React and
// React Native: the parent's own node_modules (its dev dependencies) are hidden from the bundler.
const path = require('path');
const { getDefaultConfig } = require('expo/metro-config');

const root = path.resolve(__dirname, '..');
const config = getDefaultConfig(__dirname);

config.watchFolders = [root];
config.resolver.nodeModulesPaths = [path.resolve(__dirname, 'node_modules')];
config.resolver.blockList = [new RegExp(`^${escape(path.join(root, 'node_modules'))}/.*`)];

function escape(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

module.exports = config;
