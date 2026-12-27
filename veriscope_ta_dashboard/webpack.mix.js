let mix = require('laravel-mix');
var tailwindcss = require('tailwindcss');
const webpack = require('webpack');
const autoprefixer = require('autoprefixer');
const path = require('path');
const rootPath = process.cwd();
let glob = require("glob-all");
let PurgecssPlugin = require("purgecss-webpack-plugin");

const config = {
	paths: {
		assets: path.join(rootPath, 'sass'),
		dist: path.join(rootPath, 'css'),
	},
	browsers: [
		"last 2 versions",
		"android 4",
		"opera 12"
	],
};


// Custom PurgeCSS extractor for Tailwind that allows special characters in
// class names.
//
// https://github.com/FullHuman/purgecss#extractor
class TailwindExtractor {
  static extract(content) {
    return content.match(/[A-Za-z0-9_:\/-]+/g) || [];
  }
}
// Only run PurgeCSS during production builds for faster development builds
// and so you still have the full set of utilities available during
// development.


let webpackConfig = {
	externals: {
		// require("jquery") is external and available
		//  on the global var jQuery
		//"jquery": "jQuery"
	},
	plugins: [
		new webpack.LoaderOptionsPlugin({
			test: /\.s?css$/,
			options: {
				output: { path: config.paths.dist },
				context: config.paths.assets,
				postcss: [
					autoprefixer({ browsers: config.browsers }),
				],
			},
		}),
	],
};


// Only run PurgeCSS during production builds for faster development builds
// and so you still have the full set of utilities available during
// development.
if (mix.inProduction()) {
	webpackConfig.plugins.push(new PurgecssPlugin({
			// Whitelist of classes to not extractor
			whitelist: [],
      // Specify the locations of any files you want to scan for class names.
      paths: glob.sync([
				path.join(__dirname, "resources/views/**/*.php"),
				// Some controllers return HTML, such as the buttons in tables
				path.join(__dirname, "app/**/*.php"),
				path.join(__dirname, "resources/js/**/*.vue"),
				path.join(__dirname, "resources/js/**/*.js"),
				// These libraries add their own class names when the page runs. Without
				// them here, their styles are removed and, for example, tables run off the page.
				path.join(__dirname, "node_modules/vue-good-table/dist/*.js"),
				path.join(__dirname, "node_modules/vue-tel-input/dist/*.js"),
				path.join(__dirname, "node_modules/vue-select/dist/*.js"),
				path.join(__dirname, "node_modules/vuejs-datepicker/dist/*.js"),
				path.join(__dirname, "node_modules/v-tooltip/dist/*.js"),
				path.join(__dirname, "node_modules/dropzone/dist/*.js"),
      ]),
      extractors: [
        {
          extractor: TailwindExtractor,

          // Specify the file extensions to include when scanning for
          // class names.
          extensions: ["html", "js", "php", "vue"]
        }
      ]
    })
	);
}

mix.webpackConfig(webpackConfig);

/*
 |--------------------------------------------------------------------------
 | Mix Asset Management
 |--------------------------------------------------------------------------
 |
 | Mix provides a clean, fluent API for defining some Webpack build steps
 | for your Laravel application. By default, we are compiling the Sass
 | file for the application as well as bundling up all the JS files.
 |
 */

mix.js('resources/js/app.js', 'public/js')
   .vue()
   .sass('resources/sass/app.scss', 'public/css')
	 .options({
     processCssUrls: false,
     postCss: [ tailwindcss(path.resolve(__dirname, 'tailwind-config.js')) ],
   });
