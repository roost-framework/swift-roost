# ``RoostTest``

Test Roost applications in-process, with the same middleware and response lifecycle.

## Overview

Create a ``TestApp`` to send requests without opening a server port.
Use a ``TestBrowser`` when a workflow needs cookies across requests, and inspect
the returned ``TestResponse`` for status, headers, text, or decoded JSON.

Database tests get a repository on the app's test database from
``withTestDatabase(_:_:)``, which rolls back what the test wrote. The harness also exposes application
services and in-process channel and SSE helpers.

> Important: These helpers document the Roost development API. They do not
> establish that an external transport, storage adapter, or deployment works.

## Topics

### Test an application

- <doc:TestingHTTP>
- <doc:BrowserWorkflows>
- <doc:DatabaseIsolation>
- <doc:TestingServices>

### Requests and responses

- ``TestApp``
- ``TestBrowser``
- ``TestSession``
- ``TestResponse``

### Database isolation

- ``withTestDatabase(_:_:)``
- ``withTestRollback(repository:_:)``
- ``MissingTestDatabase``

### In-process channels and presence

- ``TestChannelSocket``
- ``ChannelReply``
- ``PresenceAccessor``
