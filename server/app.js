'use strict';

const { createServer } = require('http');
const swaggerUi = require('swagger-ui-express');
const morgan = require('morgan');
const swaggerDoc = require('./api/swagger/swagger');
const { logEntryRequest, stream, logger } = require('./config/logger');
const { domainMiddleware, helmetMiddleware, rateLimitMiddleware } = require('./config/middleware');
const toolsLib = require('hollaex-tools-lib');
const { checkStatus } = require('./init');
const { API_HOST, CUSTOM_CSS } = require('./constants');
const swaggerTools = require('swagger-tools');
const cors = require('cors');

checkStatus()
	.then(() => {
		logger.info(
			'app.js Initializing API Server'
		);

		const app = require('express')();
		app.use(cors());
		// listen through pubsub for configuration/init

		//init runs, populates configuration/secrets

		//const PORT = process.env.PORT || 10010;
                const PORT = process.env.API_PORT || process.env.PORT || 10010;

		const server = createServer(app);

		module.exports = app; // for testing

		app.use(logEntryRequest);
		app.use(domainMiddleware);
		if (process.env.NODE_ENV !== 'test') {
			rateLimitMiddleware(app);
		}
		helmetMiddleware(app);

		const morganType = process.env.NODE_ENV === 'development' ? 'dev' : 'combined';
		app.use(morgan(morganType, { stream }));

		// Внутренний ledger Node Coin (loopback + service token)
		app.use('/internal', require('./api/controllers/internalLedger'));



		const options = {
			customCss: CUSTOM_CSS,
			customSiteTitle: 'API Explorer'
		};

		app.get('/', (req, res) => {
			res.redirect('/v2/health');
		});

		const initializeSwaggerSecurity = (middleware) => {
			return middleware.swaggerSecurity({
				Token: toolsLib.security.verifyAuthTokenMiddleware
			});
		};

		swaggerTools.initializeMiddleware(swaggerDoc, function (middleware) {

			app.use(middleware.swaggerMetadata());
			app.use(initializeSwaggerSecurity(middleware));

			app.use(middleware.swaggerValidator({ validateResponse: true }));
			app.use(middleware.swaggerRouter({
				useStubs: true, controllers: './api/controllers'
			}));

			// // swaggerDoc.host = API_HOST;
			if (process.env.NODE_ENV === 'production') {
				swaggerDoc.schemes = ['https'];
				Object.entries(swaggerDoc.paths).forEach(([path, pathContent], index) => {
					Object.keys(pathContent).forEach((method) => {
						if (method.indexOf('swagger') === -1) {
							if (Object.prototype.hasOwnProperty.call(pathContent[method], 'tags')) {
								const tags = pathContent[method].tags;
								const index = tags.findIndex((value) => value === 'Admin' || value === 'Notification');
								if (index > -1) {
									delete pathContent[method];
								}
							}
						}
					});
				});
			}

			app.use('/api/explorer', swaggerUi.serve, swaggerUi.setup(swaggerDoc, options));
			app.use('/api-explorer', swaggerUi.serve, swaggerUi.setup(swaggerDoc, options));

			// 404 handler for unmatched routes (returns JSON instead of HTML)
			app.use(function (req, res, next) {
				res.status(404).json({
					error: 'Not found',
					path: req.originalUrl,
					method: req.method
				});
			});

			// Custom error handler that returns JSON
			app.use(function (err, req, res, next) {
				if (typeof err !== 'object') {
					err = {
						message: String(err)
					};
				} else {
					Object.defineProperty(err, 'message', { enumerable: true });
				}
				res.status(err.statusCode || err.status || 500).json(err);
			});

			server.listen(PORT, () => {
				logger.info(`Server running on port: ${PORT}`);
			});
		});
	})
	.catch((err) => {
		let message = 'API Initialization failed';
		if (err.message) {
			message = err.message;
		}
		if (err.statusCode && err.statusCode === 402) {
			message = err.error.message;
		}
		logger.error('app/checkStatus Error ', message);
		setTimeout(() => { process.exit(1); }, 60 * 1000 * 5);
	});
