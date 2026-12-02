def jobs():
    return {
        "download": {
            "retry": {
                "delay": 5,
                "max_retries": 3,
            },
            "timeout": 60,
        },
        "upload": {
            "retry": {
                "delay": 5,
                "max_retries": 3,
            },
            "timeout": 120,
        },
        "cleanup": {
            "retry": {
                "delay": 5,
                "max_retries": 3,
            },
            "timeout": 30,
        },
    }
